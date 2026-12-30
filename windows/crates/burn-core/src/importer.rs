//! Port of `UsageImporter.swift`: imports Claude Code / Codex usage from local session logs (and
//! T3 Code's scan caches) into Burn's own store. Blocking; run it on a worker thread.

use crate::parsers::{self, Speed, UsageRow};
use crate::paths::Paths;
use crate::rates::ModelRates;
use crate::store::{self, COLUMNS, SCHEMA, SCHEMA_VERSION};
use crate::tier;
use anyhow::{Context, Result};
use rusqlite::{Connection, OptionalExtension, Statement, params};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::mpsc;
use std::time::UNIX_EPOCH;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ImportProgress {
    pub done: usize,
    pub total: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ImportResult {
    pub parsed_files: usize,
    pub new_rows: i64,
    pub total_rows: i64,
    /// True whenever at least one row in `usage` was inserted, updated or deleted.
    pub changed: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Claude,
    Codex,
    Antigravity,
}

#[derive(Clone, Debug)]
struct Job {
    path: PathBuf,
    /// The path as stored in the database (`source`, `files.path`, ids).
    key: String,
    size: i64,
    mtime: f64,
    kind: Kind,
}

fn worker_concurrency() -> usize {
    std::thread::available_parallelism().map(|n| (n.get() / 2).clamp(2, 4)).unwrap_or(2)
}

/// A row replaces an existing one with the same id only if it ranks better: log before T3 cache, then the
/// earliest timestamp, then the lowest source path; a re-import of the same source always overwrites.
/// Keeps T3's "first occurrence wins" deterministic whatever order files finish parsing in.
fn upsert_sql() -> String {
    let rest = &COLUMNS[1..];
    format!(
        "INSERT INTO usage ({}) VALUES ({}) ON CONFLICT(id) DO UPDATE SET {} WHERE ({}) AND (excluded.origin < usage.origin \
         OR (excluded.origin = usage.origin AND (excluded.source = usage.source OR excluded.ts_ms < usage.ts_ms \
         OR (excluded.ts_ms = usage.ts_ms AND excluded.source < usage.source))))",
        COLUMNS.join(","),
        COLUMNS.iter().map(|_| "?").collect::<Vec<_>>().join(","),
        rest.iter().map(|c| format!("{c}=excluded.{c}")).collect::<Vec<_>>().join(","),
        rest.iter().map(|c| format!("excluded.{c} IS NOT usage.{c}")).collect::<Vec<_>>().join(" OR "),
    )
}

/// Runs a full import with the current rate table, returning exact row counts (for CLI output).
pub fn run(paths: &Paths, progress: &(dyn Fn(ImportProgress) + Sync)) -> Result<ImportResult> {
    let result = run_internal(paths, None, true, progress);
    ModelRates::clear_cache();
    result
}

/// Background-friendly import that loads rates lazily, avoids full-table `count(*)` scans, and releases
/// the parsed rate table when finished.
pub fn run_fast(paths: &Paths, progress: &(dyn Fn(ImportProgress) + Sync)) -> Result<ImportResult> {
    let result = run_internal(paths, None, false, progress);
    ModelRates::clear_cache();
    result
}

pub fn run_with_rates(
    paths: &Paths,
    rates: &ModelRates,
    progress: &(dyn Fn(ImportProgress) + Sync),
) -> Result<ImportResult> {
    run_internal(paths, Some(rates), true, progress)
}

struct LazyRates<'a> {
    provided: Option<&'a ModelRates>,
    loaded: Option<ModelRates>,
    /// Stat-only rate stamp captured immediately BEFORE `ModelRates::load`, so mid-run file changes
    /// are never accidentally recorded under an older rate table.
    pre_load_stamp: Option<String>,
    paths: &'a Paths,
}

impl<'a> LazyRates<'a> {
    fn get(&mut self) -> &ModelRates {
        if let Some(r) = self.provided {
            return r;
        }
        if self.loaded.is_none() {
            self.pre_load_stamp = ModelRates::source_stamp(self.paths);
            self.loaded = Some(ModelRates::load(self.paths));
        }
        self.loaded.as_ref().expect("rates loaded")
    }
}

fn run_internal(
    paths: &Paths,
    provided_rates: Option<&ModelRates>,
    count_rows: bool,
    progress: &(dyn Fn(ImportProgress) + Sync),
) -> Result<ImportResult> {
    let db_path = paths.db_path();
    if let Some(dir) = db_path.parent() {
        fs::create_dir_all(dir).with_context(|| format!("create {}", dir.display()))?;
    }
    let mut conn = store::open_rw(&db_path).context("open usage database")?;
    conn.query_row("PRAGMA journal_mode=WAL", [], |_| Ok(()))?;
    conn.execute_batch("PRAGMA synchronous=NORMAL")?;
    if !migrate(&mut conn)? {
        let total_rows: i64 =
            if count_rows { conn.query_row("SELECT count(*) FROM usage", [], |r| r.get(0))? } else { 0 };
        return Ok(ImportResult { parsed_files: 0, new_rows: 0, total_rows, changed: false });
    }
    let before: i64 = if count_rows { conn.query_row("SELECT count(*) FROM usage", [], |r| r.get(0))? } else { 0 };
    let mut usage_changes: u64 = 0;
    let mut lazy_rates = LazyRates { provided: provided_rates, loaded: None, pre_load_stamp: None, paths };

    let known = known_files(&conn)?;
    // CLIProxy profiles keep separate transcripts. Use the same row IDs as the default profiles.
    let mut all = discover(&paths.claude_projects(), Kind::Claude);
    all.extend(discover(&paths.home.join(".claude-proxy").join("projects"), Kind::Claude));
    all.extend(discover(&paths.codex_sessions(), Kind::Codex));
    let proxy = paths.home.join(".codex-proxy");
    all.extend(discover(&proxy.join("sessions"), Kind::Codex));
    all.extend(discover(&proxy.join("archived_sessions"), Kind::Codex));
    all.extend(discover_antigravity(paths));
    let jobs: Vec<Job> = all.iter().filter(|j| known.get(&j.key) != Some(&(j.size, j.mtime))).cloned().collect();
    let caches = t3_caches(&paths.t3_userdata());
    let cursor_cache = t3_cursor_cache(&paths.t3_userdata());
    let total = jobs.len() + caches.len() + usize::from(cursor_cache.is_some());
    let mut done = 0;
    progress(ImportProgress { done: 0, total });

    let result = import_files(
        &conn,
        &mut lazy_rates,
        &known,
        &jobs,
        &all,
        &caches,
        cursor_cache.as_ref(),
        total,
        &mut done,
        progress,
    );
    if result.is_err() {
        // A no-op error when no transaction is open.
        let _ = conn.execute_batch("ROLLBACK");
    }
    let (parsed_files, file_changes) = result?;
    usage_changes += file_changes;

    usage_changes += import_cursor_api(&mut conn, paths, &mut lazy_rates)?;
    usage_changes += resolve_tiers(&mut conn, paths, &mut lazy_rates)?;
    usage_changes += reprice(&mut conn, paths, &mut lazy_rates)?;
    let after: i64 = if count_rows { conn.query_row("SELECT count(*) FROM usage", [], |r| r.get(0))? } else { 0 };
    if usage_changes > 0 {
        let _ = conn.query_row("PRAGMA wal_checkpoint(PASSIVE)", [], |_| Ok(()));
    }
    Ok(ImportResult { parsed_files, new_rows: after - before, total_rows: after, changed: usage_changes > 0 })
}

#[allow(clippy::too_many_arguments)]
fn import_files(
    conn: &Connection,
    lazy_rates: &mut LazyRates<'_>,
    known: &HashMap<String, (i64, f64)>,
    jobs: &[Job],
    all: &[Job],
    caches: &[Job],
    cursor_cache: Option<&Job>,
    total: usize,
    done: &mut usize,
    progress: &(dyn Fn(ImportProgress) + Sync),
) -> Result<(usize, u64)> {
    let mut upsert = conn.prepare(&upsert_sql())?;
    let mut file_stmt = conn.prepare("INSERT OR REPLACE INTO files VALUES (?,?,?)")?;
    let mut existing_ids_stmt = conn.prepare("SELECT id FROM usage WHERE source = ? AND origin = 'log'")?;
    let mut delete_row_stmt = conn.prepare("DELETE FROM usage WHERE id = ? AND source = ? AND origin = 'log'")?;
    let mut delete_file_stmt = conn.prepare("DELETE FROM files WHERE path = ?")?;
    let mut parsed_files = 0;
    let mut usage_changes: u64 = 0;
    let mut unreadable_logs = HashSet::new();

    // Logs: parsed concurrently, written serially using diff-based updates so appending to a large log
    // only inserts new rows instead of deleting and re-indexing its entire history.
    if !jobs.is_empty() {
        let rates = lazy_rates.get().clone();
        let concurrency = worker_concurrency();
        let mut batch = Batch::default();
        let next = Mutex::new(jobs.iter());
        std::thread::scope(|scope| -> Result<()> {
            let (tx, rx) = mpsc::sync_channel::<(&Job, Option<Vec<UsageRow>>)>(concurrency * 2);
            for _ in 0..concurrency.min(jobs.len()) {
                let tx = tx.clone();
                let next = &next;
                let rates = &rates;
                scope.spawn(move || {
                    loop {
                        let Some(job) = next.lock().map(|mut it| it.next()).ok().flatten() else { return };
                        let rows = parse_job(job, rates);
                        // The writer stopped (error): nothing left to do.
                        if tx.send((job, rows)).is_err() {
                            return;
                        }
                    }
                });
            }
            drop(tx);
            for (job, rows) in rx {
                *done += 1;
                if let Some(rows) = rows {
                    batch.open(conn)?;
                    let changes_before = conn.total_changes();
                    let mut existing_ids: HashSet<String> = existing_ids_stmt
                        .query_map([&job.key], |r| r.get::<_, String>(0))?
                        .collect::<rusqlite::Result<_>>()?;
                    for row in &rows {
                        existing_ids.remove(&row.id);
                        bind_row(&mut upsert, row)?;
                    }
                    if !existing_ids.is_empty() {
                        // Keep the retry marker durable if the app exits before the cache pass.
                        conn.execute("DELETE FROM meta WHERE key='cache_files_sig'", [])?;
                    }
                    for vanished in existing_ids {
                        delete_row_stmt.execute(params![vanished, &job.key])?;
                    }
                    usage_changes += conn.total_changes().saturating_sub(changes_before);
                    file_stmt.execute(params![job.key, job.size, job.mtime])?;
                    parsed_files += 1;
                    batch.file_done(conn)?;
                } else {
                    unreadable_logs.insert(job.key.clone());
                }
                progress(ImportProgress { done: *done, total });
            }
            Ok(())
        })?;
        batch.commit(conn)?;
    }

    // T3 caches, newest format first. They only contribute transcripts missing from disk and never override
    // log rows. Skip them whenever the cache files themselves did not change, no previously tracked log
    // disappeared from disk, and no log row was removed (which could uncover a fallback cache row).
    let mut covered: HashSet<String> = all.iter().map(|j| j.key.clone()).collect();
    let deleted_paths: Vec<&String> = known.keys().filter(|k| !covered.contains(k.as_str())).collect();
    let mut sig_parts: Vec<String> = vec![format!("t3-cache-v{}", parsers::MAX_T3_CACHE_VERSION)];
    sig_parts.extend(caches.iter().map(|c| format!("{}|{}|{}", c.key, c.size, swift_double(c.mtime))));
    // Failed reads have no files entry to report a later disappearance.
    let mut unreadable: Vec<_> = unreadable_logs.into_iter().collect();
    unreadable.sort_unstable();
    sig_parts.extend(unreadable);
    let cache_files_sig = digest(&sig_parts);
    let stored: Option<String> =
        conn.query_row("SELECT value FROM meta WHERE key='cache_files_sig'", [], |r| r.get(0)).optional()?;
    if deleted_paths.is_empty() && stored.as_deref() == Some(cache_files_sig.as_str()) {
        *done += caches.len();
        progress(ImportProgress { done: *done, total });
    } else {
        conn.execute_batch("BEGIN")?;
        let changes_before = conn.total_changes();
        let mut complete = true;
        for c in caches {
            let rates = lazy_rates.get();
            if let Ok(files) = parsers::parse_t3_cache_excluding(&c.path, &covered) {
                for f in &files {
                    let project = (f.provider == "claude").then(|| parent_name(&f.path)).flatten();
                    for row in parsers::make_rows(&f.records, &f.path, "t3-cache", project.as_deref(), rates) {
                        bind_row(&mut upsert, &row)?;
                    }
                }
                // A path seen in a newer cache is not taken again from an older one.
                covered.extend(files.into_iter().map(|f| f.path));
                parsed_files += 1;
            } else {
                complete = false;
            }
            *done += 1;
            progress(ImportProgress { done: *done, total });
        }
        usage_changes += conn.total_changes().saturating_sub(changes_before);
        for path in deleted_paths {
            delete_file_stmt.execute([path])?;
        }
        let signature = if complete { cache_files_sig.as_str() } else { "" };
        conn.execute("INSERT OR REPLACE INTO meta VALUES ('cache_files_sig', ?)", [signature])?;
        conn.execute_batch("COMMIT")?;
    }

    if let Some(c) = cursor_cache {
        let sig = digest(&[format!("{}|{}|{}", c.key, c.size, swift_double(c.mtime))]);
        let stored_cursor: Option<String> =
            conn.query_row("SELECT value FROM meta WHERE key='cursor_cache_sig'", [], |r| r.get(0)).optional()?;
        if stored_cursor.as_deref() != Some(sig.as_str()) {
            let rates = lazy_rates.get();
            conn.execute_batch("BEGIN")?;
            let changes_before = conn.total_changes();
            let parsed = crate::cursor::parse_t3_account_cache(&c.path);
            let signature = if parsed.is_ok() { sig.as_str() } else { "" };
            if let Ok(batches) = parsed {
                for b in batches {
                    let src = format!("cursor-account:{}", b.account_key);
                    for row in parsers::make_rows(&b.records, &src, "t3-cache", None, rates) {
                        bind_row(&mut upsert, &row)?;
                    }
                }
                parsed_files += 1;
            }
            usage_changes += conn.total_changes().saturating_sub(changes_before);
            conn.execute("INSERT OR REPLACE INTO meta VALUES ('cursor_cache_sig', ?)", [signature])?;
            conn.execute_batch("COMMIT")?;
        }
        *done += 1;
        progress(ImportProgress { done: *done, total });
    }
    Ok((parsed_files, usage_changes))
}

/// Incrementally syncs Cursor billed usage events from Cursor's DashboardService API.
/// Failures are ignored so offline or signed-out states never break local log imports.
fn import_cursor_api(conn: &mut Connection, paths: &Paths, lazy_rates: &mut LazyRates<'_>) -> Result<u64> {
    let Some(token) = crate::cursor::resolve_access_token(paths) else { return Ok(0) };
    let now_ms = crate::limits::http::now_ms();
    let saved_account: Option<String> =
        conn.query_row("SELECT value FROM meta WHERE key='cursor_sync_account'", [], |r| r.get(0)).optional()?;
    let saved_until: Option<i64> = conn
        .query_row("SELECT value FROM meta WHERE key='cursor_sync_until_ms'", [], |r| r.get::<_, String>(0))
        .optional()?
        .and_then(|s| s.parse().ok());
    let saved_at: Option<i64> = conn
        .query_row("SELECT value FROM meta WHERE key='cursor_sync_at_ms'", [], |r| r.get::<_, String>(0))
        .optional()?
        .and_then(|s| s.parse().ok());
    let jwt_account = crate::cursor::account_key_from_jwt(&token);

    if let (Some(jwt), Some(at)) = (&jwt_account, saved_at)
        && saved_account.as_deref() == Some(jwt.as_str())
        && now_ms - at < crate::cursor::MIN_REFRESH_INTERVAL_MS
    {
        return Ok(0);
    }
    let same_account = match &jwt_account {
        Some(jwt) => saved_account.as_deref() == Some(jwt.as_str()),
        None => saved_account.is_some(),
    };
    let mut since_ms = if same_account {
        saved_until.unwrap_or(0).saturating_sub(crate::cursor::OVERLAP_MS).max(0).min(now_ms)
    } else {
        0
    };

    let batch = match crate::cursor::fetch_account_usage(&token, since_ms, now_ms) {
        Ok(first) => {
            if since_ms > 0 && saved_account.as_deref() != Some(first.account_key.as_str()) {
                since_ms = 0;
                match crate::cursor::fetch_account_usage(&token, 0, now_ms) {
                    Ok(full) => full,
                    Err(_) => return Ok(0),
                }
            } else {
                first
            }
        }
        Err(_) => return Ok(0),
    };

    let rates = lazy_rates.get();
    let source = format!("cursor-account:{}", batch.account_key);
    let rows = parsers::make_rows(&batch.records, &source, "api", None, rates);
    let tx = conn.transaction()?;
    let delta = {
        let changes_before = tx.total_changes();
        let existing_ids: HashSet<String> = {
            let mut s =
                tx.prepare("SELECT id FROM usage WHERE source = ? AND origin = 'api' AND ts_ms >= ? AND ts_ms <= ?")?;
            s.query_map(params![source, since_ms, now_ms], |r| r.get::<_, String>(0))?
                .collect::<rusqlite::Result<_>>()?
        };
        let mut upsert = tx.prepare(&upsert_sql())?;
        let mut new_ids: HashSet<&str> = HashSet::with_capacity(rows.len());
        for row in &rows {
            new_ids.insert(row.id.as_str());
            bind_row(&mut upsert, row)?;
        }
        let mut del = tx.prepare("DELETE FROM usage WHERE id = ? AND source = ? AND origin = 'api'")?;
        for vanished in existing_ids.iter().filter(|id| !new_ids.contains(id.as_str())) {
            del.execute(params![vanished, source])?;
        }
        let delta = tx.total_changes().saturating_sub(changes_before);
        tx.execute("INSERT OR REPLACE INTO meta VALUES ('cursor_sync_account', ?)", [&batch.account_key])?;
        tx.execute("INSERT OR REPLACE INTO meta VALUES ('cursor_sync_until_ms', ?)", [now_ms.to_string()])?;
        tx.execute("INSERT OR REPLACE INTO meta VALUES ('cursor_sync_at_ms', ?)", [now_ms.to_string()])?;
        delta
    };
    tx.commit()?;
    Ok(delta)
}

fn parse_job(job: &Job, rates: &ModelRates) -> Option<Vec<UsageRow>> {
    let records = match job.kind {
        Kind::Claude => parsers::parse_claude_records(&job.path).ok()?,
        Kind::Codex => parsers::parse_codex_records(&job.path).ok()?,
        Kind::Antigravity => crate::antigravity::parse_database(&job.path)?,
    };
    let project = match job.kind {
        Kind::Claude => parent_name(&job.key),
        Kind::Codex | Kind::Antigravity => None,
    };
    Some(parsers::make_rows(&records, &job.key, "log", project.as_deref(), rates))
}

/// Name of the directory holding `path` (Claude's per-project folder).
fn parent_name(path: &str) -> Option<String> {
    Path::new(path).parent()?.file_name().map(|n| n.to_string_lossy().into_owned())
}

fn bind_row(stmt: &mut Statement<'_>, r: &UsageRow) -> rusqlite::Result<usize> {
    stmt.execute(params![
        r.id,
        r.provider,
        r.model,
        r.ts_ms,
        r.ts,
        r.day,
        r.session,
        r.project,
        r.totals.uncached,
        r.totals.cached,
        r.totals.cache_creation,
        r.totals.output,
        r.totals.reasoning,
        r.speed.as_str(),
        r.reported_cost,
        r.rate_model,
        r.tier_turn,
        r.cost,
        r.origin,
        r.source,
        r.totals.cache_creation_1h,
    ])
}

/// Migrates the store when parsing or pricing semantics change. Upgrades from v3/v4/v5 add `cache_write_1h`
/// and re-index files on disk and T3 scan caches in place so retained history stays intact.
/// Returns `Ok(false)` when the database has a newer schema version than this build and must be left untouched.
fn migrate(conn: &mut Connection) -> Result<bool> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT)")?;
    let version: Option<String> =
        conn.query_row("SELECT value FROM meta WHERE key='schema_version'", [], |r| r.get(0)).optional()?;
    if let (Some(cur), Ok(target)) =
        (version.as_deref().and_then(|v| v.parse::<u32>().ok()), SCHEMA_VERSION.parse::<u32>())
        && cur > target
    {
        return Ok(false);
    }
    if matches!(version.as_deref(), Some("3" | "4" | "5")) {
        let tx = conn.transaction()?;
        let has_col: i64 =
            tx.query_row("SELECT count(*) FROM pragma_table_info('usage') WHERE name='cache_write_1h'", [], |r| {
                r.get(0)
            })?;
        if has_col == 0 {
            tx.execute_batch("ALTER TABLE usage ADD COLUMN cache_write_1h INTEGER NOT NULL DEFAULT 0")?;
        }
        if matches!(version.as_deref(), Some("3" | "4")) {
            tx.execute_batch("DELETE FROM usage WHERE provider = 'antigravity'")?;
        }
        tx.execute_batch("DELETE FROM files; DELETE FROM meta WHERE key IN ('cache_sig', 'cache_files_sig', 'rates_hash', 'rates_stamp')")?;
        tx.execute("INSERT OR REPLACE INTO meta VALUES ('schema_version', ?)", [SCHEMA_VERSION])?;
        tx.commit()?;
    } else if version.as_deref() != Some(SCHEMA_VERSION) {
        let tx = conn.transaction()?;
        tx.execute_batch(
            "DROP VIEW IF EXISTS daily; DROP TABLE IF EXISTS usage; DROP TABLE IF EXISTS files; DELETE FROM meta",
        )?;
        tx.execute_batch(SCHEMA)?;
        tx.execute("INSERT INTO meta VALUES ('schema_version', ?)", [SCHEMA_VERSION])?;
        tx.commit()?;
    }
    conn.execute_batch(SCHEMA)?;
    Ok(true)
}

struct Pending {
    id: String,
    request: tier::Request,
    rate_model: Option<String>,
    tokens: [i64; 5],
    reported: Option<f64>,
}

/// Fills in the speed of Codex turns that carry no `thread_settings_applied`, from T3's database.
fn resolve_tiers(conn: &mut Connection, paths: &Paths, lazy_rates: &mut LazyRates<'_>) -> Result<u64> {
    // Covering scan on `usage_pending_tier` avoids reading main table pages when nothing changed.
    let pending_ids: Vec<String> = {
        let mut s =
            conn.prepare("SELECT id FROM usage WHERE tier_turn IS NOT NULL AND session_id IS NOT NULL ORDER BY id")?;
        s.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<_>>()?
    };
    if pending_ids.is_empty() {
        return Ok(0);
    }
    let db_stamp = tier::db_stamp(paths);
    let mut parts = Vec::with_capacity(pending_ids.len() + 1);
    parts.push(db_stamp.clone());
    parts.extend(pending_ids.iter().cloned());
    let current_sig = digest(&parts);
    let stored: Option<String> =
        conn.query_row("SELECT value FROM meta WHERE key='tier_sig'", [], |r| r.get(0)).optional()?;
    if stored.as_deref() == Some(current_sig.as_str()) {
        return Ok(0);
    }

    let pending: Vec<Pending> = {
        let mut find = conn.prepare(
            "SELECT id, session_id, tier_turn, model, rate_model, input, cache_read, cache_write, cache_write_1h, output, reported_cost \
             FROM usage WHERE tier_turn IS NOT NULL AND session_id IS NOT NULL",
        )?;
        find.query_map([], |r| {
            Ok(Pending {
                id: r.get(0)?,
                request: tier::Request {
                    session: r.get(1)?,
                    turn: r.get(2)?,
                    model: r.get::<_, Option<String>>(3)?.unwrap_or_default(),
                },
                rate_model: r.get(4)?,
                tokens: [r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?, r.get(9)?],
                reported: r.get(10)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?
    };
    let mut requests: Vec<tier::Request> =
        pending.iter().map(|p| p.request.clone()).collect::<HashSet<_>>().into_iter().collect();
    requests.sort_by(|a, b| a.turn.cmp(&b.turn));
    let resolved: HashMap<tier::Request, Speed> = tier::resolve(paths, &requests);
    let mut remaining_ids: Vec<&str> =
        pending.iter().filter(|p| !resolved.contains_key(&p.request)).map(|p| p.id.as_str()).collect();
    remaining_ids.sort();
    let mut rem_parts = Vec::with_capacity(remaining_ids.len() + 1);
    rem_parts.push(db_stamp);
    rem_parts.extend(remaining_ids.into_iter().map(String::from));
    let sig = digest(&rem_parts);
    let tx = conn.transaction()?;
    let delta = if !resolved.is_empty() {
        let rates = lazy_rates.get();
        let changes_before = tx.total_changes();
        let mut update = tx.prepare("UPDATE usage SET speed=?, tier_turn=NULL, cost_usd=? WHERE id=?")?;
        for p in &pending {
            let Some(&speed) = resolved.get(&p.request) else { continue };
            let [u, c, w, w1h, o] = p.tokens;
            let cost = rates.cost(&p.request.model, p.rate_model.as_deref(), speed, u, c, w, w1h, o, p.reported);
            update.execute(params![speed.as_str(), cost, p.id])?;
        }
        tx.total_changes().saturating_sub(changes_before)
    } else {
        0
    };
    tx.execute("INSERT OR REPLACE INTO meta VALUES ('tier_sig', ?)", [&sig])?;
    tx.commit()?;
    Ok(delta)
}

/// Recomputes every stored cost when the rate table (or T3's price overrides) changed since the last import.
fn reprice(conn: &mut Connection, paths: &Paths, lazy_rates: &mut LazyRates<'_>) -> Result<u64> {
    let stored_hash: Option<String> =
        conn.query_row("SELECT value FROM meta WHERE key='rates_hash'", [], |r| r.get(0)).optional()?;
    if lazy_rates.provided.is_none()
        && lazy_rates.loaded.is_none()
        && let (Some(stamp), Some(hash)) = (ModelRates::source_stamp(paths), stored_hash.as_deref())
    {
        let expected = format!("{stamp}|{hash}");
        let stored_stamp: Option<String> =
            conn.query_row("SELECT value FROM meta WHERE key='rates_stamp'", [], |r| r.get(0)).optional()?;
        if stored_stamp.as_deref() == Some(expected.as_str()) {
            return Ok(0);
        }
    }
    let rates = lazy_rates.get().clone();
    let pre_load_stamp = lazy_rates.pre_load_stamp.clone();
    if stored_hash.as_deref() == Some(rates.hash.as_str()) {
        if let Some(ref stamp) = pre_load_stamp {
            conn.execute("INSERT OR REPLACE INTO meta VALUES ('rates_stamp', ?)", [format!("{stamp}|{}", rates.hash)])?;
        }
        return Ok(0);
    }
    // An unusable table (offline, no cache) must not zero out costs that were priced earlier. Rows imported now
    // are unpriced, so forget the stored hash: the next run with real rates re-prices everything.
    if rates.table.is_empty() {
        conn.execute_batch("DELETE FROM meta WHERE key IN ('rates_hash', 'rates_stamp')")?;
        return Ok(0);
    }
    let changes: Vec<(String, f64)> = {
        let mut find = conn.prepare(
            "SELECT id, model, rate_model, speed, input, cache_read, cache_write, cache_write_1h, output, reported_cost, cost_usd FROM usage",
        )?;
        let rows = find.query_map([], |r| {
            let model: Option<String> = r.get(1)?;
            let rate_model: Option<String> = r.get(2)?;
            let speed: Option<String> = r.get(3)?;
            let cost = rates.cost(
                model.as_deref().unwrap_or(""),
                rate_model.as_deref(),
                speed.as_deref().and_then(Speed::parse).unwrap_or(Speed::Standard),
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
                r.get(7)?,
                r.get(8)?,
                r.get(9)?,
            );
            let old: f64 = r.get(10)?;
            Ok((r.get::<_, String>(0)?, cost, old))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (id, cost, old) = row?;
            if cost != old {
                out.push((id, cost));
            }
        }
        out
    };
    let tx = conn.transaction()?;
    let delta = {
        let changes_before = tx.total_changes();
        let mut update = tx.prepare("UPDATE usage SET cost_usd=? WHERE id=?")?;
        for (id, cost) in &changes {
            update.execute(params![cost, id])?;
        }
        tx.total_changes().saturating_sub(changes_before)
    };
    tx.execute("INSERT OR REPLACE INTO meta VALUES ('rates_hash', ?)", [&rates.hash])?;
    if let Some(ref stamp) = pre_load_stamp {
        tx.execute("INSERT OR REPLACE INTO meta VALUES ('rates_stamp', ?)", [format!("{stamp}|{}", rates.hash)])?;
    } else {
        tx.execute("DELETE FROM meta WHERE key='rates_stamp'", [])?;
    }
    tx.commit()?;
    Ok(delta)
}

/// Groups several files into one transaction.
#[derive(Default)]
struct Batch {
    pending: usize,
}

impl Batch {
    fn open(&mut self, conn: &Connection) -> rusqlite::Result<()> {
        if self.pending == 0 {
            conn.execute_batch("BEGIN")?;
            self.pending = 1;
        }
        Ok(())
    }

    fn file_done(&mut self, conn: &Connection) -> rusqlite::Result<()> {
        self.pending += 1;
        if self.pending > 40 {
            self.commit(conn)?;
        }
        Ok(())
    }

    fn commit(&mut self, conn: &Connection) -> rusqlite::Result<()> {
        if self.pending > 0 {
            conn.execute_batch("COMMIT")?;
            self.pending = 0;
        }
        Ok(())
    }
}

fn digest(parts: &[String]) -> String {
    let mut h = Sha256::new();
    for p in parts {
        h.update(p.as_bytes());
        h.update([0u8]);
    }
    crate::util::hex(&h.finalize())
}

/// Shortest round-trip form, like Swift's `"\(double)"` (only used inside signatures).
fn swift_double(v: f64) -> String {
    format!("{v:?}")
}

fn known_files(conn: &Connection) -> rusqlite::Result<HashMap<String, (i64, f64)>> {
    let mut s = conn.prepare("SELECT path, size, mtime FROM files")?;
    let rows = s.query_map([], |r| Ok((r.get::<_, String>(0)?, (r.get::<_, i64>(1)?, r.get::<_, f64>(2)?))))?;
    rows.collect()
}

fn file_stat(path: &Path) -> Option<(i64, f64)> {
    let m = fs::metadata(path).ok()?;
    let t = m.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some((m.len() as i64, t.as_secs() as f64 + f64::from(t.subsec_nanos()) / 1e9))
}

/// Every `*.jsonl` below `root`, hidden directories included (T3 walks them too). Symlinked folders are not followed.
fn discover(root: &Path, kind: Kind) -> Vec<Job> {
    let mut out = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = fs::read_dir(&dir) else { continue };
        for e in entries.flatten() {
            let path = e.path();
            let Ok(ft) = e.file_type() else { continue };
            if ft.is_dir() {
                stack.push(path);
            } else if path.extension().is_some_and(|x| x == "jsonl")
                && let Some((size, mtime)) = file_stat(&path)
            {
                out.push(Job { key: path.to_string_lossy().into_owned(), path, size, mtime, kind });
            }
        }
    }
    out
}

/// Antigravity conversation `.db` files; fingerprint includes `-wal` so live turns trigger re-import.
fn discover_antigravity(paths: &Paths) -> Vec<Job> {
    let mut seen: HashSet<PathBuf> = HashSet::new();
    let mut out = Vec::new();
    for root in crate::antigravity::conversation_dirs(paths) {
        let mut stack = vec![root];
        while let Some(dir) = stack.pop() {
            let Ok(entries) = fs::read_dir(&dir) else { continue };
            for e in entries.flatten() {
                let path = e.path();
                let Ok(ft) = e.file_type() else { continue };
                if ft.is_symlink() {
                    continue;
                }
                if ft.is_dir() {
                    stack.push(path);
                } else if path.extension().is_some_and(|x| x == "db") {
                    let canonical = fs::canonicalize(&path).unwrap_or(path);
                    if !seen.insert(canonical.clone()) {
                        continue;
                    }
                    let Some((size, mtime)) = file_stat(&canonical) else { continue };
                    let mut wal_os = canonical.as_os_str().to_os_string();
                    wal_os.push("-wal");
                    let wal = file_stat(Path::new(&wal_os));
                    out.push(Job {
                        key: canonical.to_string_lossy().into_owned(),
                        path: canonical,
                        size: size + wal.map_or(0, |w| w.0),
                        mtime: mtime.max(wal.map_or(0.0, |w| w.1)),
                        kind: Kind::Antigravity,
                    });
                }
            }
        }
    }
    out
}

/// T3's Cursor account cache (`usage-cursor-account-cache-v2.json`), if present.
fn t3_cursor_cache(dir: &Path) -> Option<Job> {
    let path = dir.join("usage-cursor-account-cache-v2.json");
    let (size, mtime) = file_stat(&path)?;
    Some(Job { key: path.to_string_lossy().into_owned(), path, size, mtime, kind: Kind::Claude })
}

/// T3 scan caches, newest format first.
fn t3_caches(dir: &Path) -> Vec<Job> {
    let Ok(entries) = fs::read_dir(dir) else { return Vec::new() };
    let mut names: Vec<String> = entries
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with("usage-scan-cache") && n.ends_with(".json"))
        .collect();
    names.sort_by(|a, b| (parsers::t3_cache_version(b), b).cmp(&(parsers::t3_cache_version(a), a)));
    names
        .into_iter()
        .filter_map(|n| {
            let path = dir.join(&n);
            let (size, mtime) = file_stat(&path)?;
            Some(Job { key: path.to_string_lossy().into_owned(), path, size, mtime, kind: Kind::Claude })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrate_preserves_newer_schema() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)").unwrap();
        conn.execute_batch(SCHEMA).unwrap();
        conn.execute("INSERT INTO meta VALUES ('schema_version', '99')", []).unwrap();
        conn.execute(
            "INSERT INTO usage (id, provider, ts_ms, ts, day, cost_usd, origin) VALUES ('keep', 'codex', 1, '2026-01-01T00:00:00', '2026-01-01', 12.5, 't3-cache')",
            [],
        )
        .unwrap();

        assert!(!migrate(&mut conn).unwrap());
        let rows: i64 = conn.query_row("SELECT count(*) FROM usage WHERE id = 'keep'", [], |r| r.get(0)).unwrap();
        let ver: String =
            conn.query_row("SELECT value FROM meta WHERE key = 'schema_version'", [], |r| r.get(0)).unwrap();
        assert_eq!(rows, 1);
        assert_eq!(ver, "99");
    }
}
