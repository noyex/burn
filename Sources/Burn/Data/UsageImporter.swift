import CryptoKit
import Foundation
import SQLite3

struct ImportProgress: Sendable {
    let done: Int
    let total: Int
}

/// Imports Claude Code / Codex usage from local session logs (and T3 Code's caches) into Burn's own store.
actor UsageImporter {
    static let shared = UsageImporter()

    private struct Job: Sendable {
        let path: String
        let size: Int64
        let mtime: Double
        let kind: Kind
        enum Kind: Sendable { case claude, codex, antigravity }
    }

    private struct Parsed: Sendable {
        let job: Job
        let rows: [UsageRow]?
    }

    private static let columns = UsageStore.columns.joined(separator: ",")
    private static let placeholders = UsageStore.columns.map { _ in "?" }.joined(separator: ",")
    /// A row replaces an existing one with the same id only if it ranks better: log before T3 cache, then the
    /// earliest timestamp, then the lowest source path; a re-import of the same source always overwrites.
    /// Keeps T3's "first occurrence wins" deterministic whatever order files finish parsing in.
    private static let upsert = "INSERT INTO usage (\(columns)) VALUES (\(placeholders)) ON CONFLICT(id) DO UPDATE SET "
        + UsageStore.columns.dropFirst().map { "\($0)=excluded.\($0)" }.joined(separator: ",")
        + " WHERE (" + UsageStore.columns.dropFirst().map { "excluded.\($0) IS NOT usage.\($0)" }.joined(separator: " OR ") + ")"
        + " AND (excluded.origin < usage.origin OR (excluded.origin = usage.origin AND (excluded.source = usage.source"
        + " OR excluded.ts_ms < usage.ts_ms OR (excluded.ts_ms = usage.ts_ms AND excluded.source < usage.source))))"
    private static let concurrency = 6

    func run(progress: @escaping @Sendable (ImportProgress) -> Void) async throws -> (parsedFiles: Int, newRows: Int, totalRows: Int) {
        try FileManager.default.createDirectory(atPath: (UsageStore.dbPath as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        let conn = try SQLiteConnection(path: UsageStore.dbPath)
        _ = try conn.scalarText("PRAGMA journal_mode=WAL")
        try conn.exec("PRAGMA synchronous=NORMAL")
        guard try Self.migrate(conn) else {
            let existing = try conn.scalarInt("SELECT count(*) FROM usage")
            return (0, 0, existing)
        }
        let before = try conn.scalarInt("SELECT count(*) FROM usage")

        let rates = await ModelRates.load()
        let known = try knownFiles(conn)
        let home = NSHomeDirectory()
        // CLIProxy profiles keep separate transcripts. Use the same row IDs as the default profiles.
        let all = Self.discover(home + "/.claude/projects", kind: .claude)
            + Self.discover(home + "/.claude-proxy/projects", kind: .claude)
            + Self.discover(home + "/.codex/sessions", kind: .codex)
            + Self.discover(home + "/.codex-proxy/sessions", kind: .codex)
            + Self.discover(home + "/.codex-proxy/archived_sessions", kind: .codex)
            + Self.discoverAntigravity(home: home)
        let jobs = all.filter { j in known[j.path].map { $0 != (j.size, j.mtime) } ?? true }
        let caches = Self.t3Caches(in: home + "/.t3/userdata")
        let cursorCache = Self.t3CursorCache(in: home + "/.t3/userdata")
        let total = jobs.count + caches.count + (cursorCache == nil ? 0 : 1)
        var done = 0
        progress(ImportProgress(done: 0, total: total))

        let upsertStmt = try conn.prepare(Self.upsert)
        let fileStmt = try conn.prepare("INSERT OR REPLACE INTO files VALUES (?,?,?)")
        let clearStmt = try conn.prepare("DELETE FROM usage WHERE source = ? AND origin = 'log'")
        defer { sqlite3_finalize(upsertStmt); sqlite3_finalize(fileStmt); sqlite3_finalize(clearStmt) }
        let batch = Batch(conn)

        // Logs: parsed concurrently, written serially. Raw logs are the source of truth, so a changed file replaces its rows.
        var parsedFiles = 0
        do {
        try await withThrowingTaskGroup(of: Parsed.self) { group in
            var iterator = jobs.makeIterator()
            func spawn() {
                guard let job = iterator.next() else { return }
                group.addTask {
                    let records: [UsageRecord]? = switch job.kind {
                    case .claude: try? parseClaudeRecords(path: job.path)
                    case .codex: try? parseCodexRecords(path: job.path)
                    case .antigravity: try? AntigravityUsage.parseDatabase(path: job.path)
                    }
                    let project = job.kind == .claude ? URL(fileURLWithPath: job.path).deletingLastPathComponent().lastPathComponent : nil
                    return Parsed(job: job, rows: records.map { makeRows($0, path: job.path, origin: "log", project: project, rates: rates) })
                }
            }
            for _ in 0..<Self.concurrency { spawn() }
            while let r = try await group.next() {
                spawn()
                done += 1
                if let rows = r.rows {
                    try batch.open()
                    bindText(clearStmt, 1, r.job.path)
                    try conn.run(clearStmt)
                    for row in rows { try Self.bind(upsertStmt, row); try conn.run(upsertStmt) }
                    try Self.recordFile(fileStmt, r.job.path, r.job.size, r.job.mtime, conn)
                    parsedFiles += 1
                    try batch.fileDone()
                }
                progress(ImportProgress(done: done, total: total))
            }
        }
        try batch.commit()

        // T3 caches, newest format first. They only contribute transcripts that are gone from disk (T3 does the same
        // for retained history), and never override log rows. Their rows depend only on the cache files and on which
        // log paths exist, so nothing is re-read when neither changed and no log was (re)parsed.
        var covered = Set(all.map(\.path))
        let cacheSig = Self.digest(
            ["t3-cache-v\(maxT3CacheVersion)"]
            + caches.map { "\($0.path)|\($0.size)|\($0.mtime)" }
            + ["--"]
            + covered.sorted()
        )
        if jobs.isEmpty, try conn.scalarText("SELECT value FROM meta WHERE key='cache_sig'") == cacheSig {
            done += caches.count
            progress(ImportProgress(done: done, total: total))
        } else {
        try conn.exec("BEGIN")
        for c in caches {
            if let files = try? parseT3Cache(path: c.path) {
                for f in files where !covered.contains(f.path) {
                    let project = f.provider == "claude" ? URL(fileURLWithPath: f.path).deletingLastPathComponent().lastPathComponent : nil
                    for row in makeRows(f.records, path: f.path, origin: "t3-cache", project: project, rates: rates) {
                        try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
                    }
                }
                // A path seen in a newer cache is not taken again from an older one.
                covered.formUnion(files.map(\.path))
                parsedFiles += 1
            }
            done += 1
            progress(ImportProgress(done: done, total: total))
        }
        try conn.exec("INSERT OR REPLACE INTO meta VALUES ('cache_sig', '\(cacheSig)')")
        try conn.exec("COMMIT")
        }
        if let cursorCache {
            let sig = Self.digest(["\(cursorCache.path)|\(cursorCache.size)|\(cursorCache.mtime)"])
            if try conn.scalarText("SELECT value FROM meta WHERE key='cursor_cache_sig'") != sig {
                try conn.exec("BEGIN")
                if let batches = try? CursorUsage.parseT3AccountCache(path: cursorCache.path) {
                    for b in batches {
                        let src = "cursor-account:\(b.accountKey)"
                        for row in makeRows(b.records, path: src, origin: "t3-cache", project: nil, rates: rates) {
                            try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
                        }
                    }
                    parsedFiles += 1
                }
                let metaStmt = try conn.prepare("INSERT OR REPLACE INTO meta VALUES ('cursor_cache_sig', ?)")
                defer { sqlite3_finalize(metaStmt) }
                bindText(metaStmt, 1, sig)
                try conn.run(metaStmt)
                try conn.exec("COMMIT")
            }
            done += 1
            progress(ImportProgress(done: done, total: total))
        }
        } catch {
            try? conn.exec("ROLLBACK")   // no-op error when no transaction is open
            throw error
        }

        try await importCursorAPI(conn, rates: rates, upsertStmt: upsertStmt)
        try resolveTiers(conn, rates)
        try reprice(conn, rates)
        let after = try conn.scalarInt("SELECT count(*) FROM usage")
        _ = try? conn.scalarText("PRAGMA wal_checkpoint(PASSIVE)")
        return (parsedFiles, after - before, after)
    }

    // MARK: - Steps

    /// Migrates the store when parsing or pricing semantics change. Upgrades from v3/v4/v5 add `cache_write_1h`
    /// and re-index files on disk and T3 scan caches in place so retained history stays intact.
    /// Returns `false` if the database has a newer schema version than this build and must be left untouched.
    static func migrate(_ conn: SQLiteConnection) throws -> Bool {
        try conn.exec("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT)")
        let current = try conn.scalarText("SELECT value FROM meta WHERE key='schema_version'")
        if let cur = current.flatMap(Int.init), let target = Int(UsageStore.schemaVersion), cur > target {
            NSLog("Burn: skipping import (usage.sqlite schema v\(cur) is newer than v\(target))")
            return false
        }
        if current == "3" || current == "4" || current == "5" {
            try conn.exec("BEGIN")
            do {
                if try conn.scalarInt("SELECT count(*) FROM pragma_table_info('usage') WHERE name='cache_write_1h'") == 0 {
                    try conn.exec("ALTER TABLE usage ADD COLUMN cache_write_1h INTEGER NOT NULL DEFAULT 0")
                }
                if current == "3" || current == "4" {
                    try conn.exec("DELETE FROM usage WHERE provider = 'antigravity'")
                }
                try conn.exec("DELETE FROM files; DELETE FROM meta WHERE key IN ('cache_sig', 'rates_hash')")
                try conn.exec("INSERT OR REPLACE INTO meta VALUES ('schema_version', '\(UsageStore.schemaVersion)')")
                try conn.exec("COMMIT")
            } catch {
                try? conn.exec("ROLLBACK")
                throw error
            }
        } else if current != UsageStore.schemaVersion {
            try conn.exec("BEGIN")
            do {
                try conn.exec("DROP VIEW IF EXISTS daily; DROP TABLE IF EXISTS usage; DROP TABLE IF EXISTS files; DELETE FROM meta")
                try conn.exec(UsageStore.schema)
                try conn.exec("INSERT INTO meta VALUES ('schema_version', '\(UsageStore.schemaVersion)')")
                try conn.exec("COMMIT")
            } catch {
                try? conn.exec("ROLLBACK")
                throw error
            }
        }
        try conn.exec(UsageStore.schema)
        return true
    }

    /// Incrementally syncs Cursor billed usage events from Cursor's DashboardService API.
    /// Failures are logged and ignored so offline or signed-out states never break local log imports.
    private func importCursorAPI(_ conn: SQLiteConnection, rates: ModelRates, upsertStmt: OpaquePointer) async throws {
        guard let token = await CursorUsage.resolveAccessToken() else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let savedAccount = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_account'")
        let savedUntil = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_until_ms'").flatMap(Int64.init)
        let savedAt = try conn.scalarText("SELECT value FROM meta WHERE key='cursor_sync_at_ms'").flatMap(Int64.init)
        let jwtAccount = CursorUsage.accountKey(fromJWT: token)

        if let jwtAccount, savedAccount == jwtAccount, let savedAt, nowMs - savedAt < CursorUsage.minRefreshIntervalMs {
            return
        }
        let sameAccount = jwtAccount == nil ? (savedAccount != nil) : (savedAccount == jwtAccount)
        var sinceMs: Int64 = sameAccount ? min(nowMs, max(0, (savedUntil ?? 0) - CursorUsage.overlapMs)) : 0

        let batch: CursorUsage.AccountBatch
        do {
            let first = try await CursorUsage.fetchAccountUsage(token: token, sinceMs: sinceMs, untilMs: nowMs)
            if sinceMs > 0, first.accountKey != savedAccount {
                sinceMs = 0
                batch = try await CursorUsage.fetchAccountUsage(token: token, sinceMs: 0, untilMs: nowMs)
            } else {
                batch = first
            }
        } catch {
            NSLog("Burn: cursor usage sync failed: \(error)")
            return
        }

        let source = "cursor-account:\(batch.accountKey)"
        let clearCursor = try conn.prepare("DELETE FROM usage WHERE source = ? AND origin = 'api' AND ts_ms >= ? AND ts_ms <= ?")
        let metaStmt = try conn.prepare("INSERT OR REPLACE INTO meta VALUES (?, ?)")
        defer { sqlite3_finalize(clearCursor); sqlite3_finalize(metaStmt) }

        try conn.exec("BEGIN")
        do {
            bindText(clearCursor, 1, source)
            sqlite3_bind_int64(clearCursor, 2, sinceMs)
            sqlite3_bind_int64(clearCursor, 3, nowMs)
            try conn.run(clearCursor)

            for row in makeRows(batch.records, path: source, origin: "api", project: nil, rates: rates) {
                try Self.bind(upsertStmt, row); try conn.run(upsertStmt)
            }

            for (k, v) in [
                ("cursor_sync_account", batch.accountKey),
                ("cursor_sync_until_ms", String(nowMs)),
                ("cursor_sync_at_ms", String(nowMs)),
            ] {
                bindText(metaStmt, 1, k); bindText(metaStmt, 2, v)
                try conn.run(metaStmt)
            }
            try conn.exec("COMMIT")
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    /// Fills in the speed of Codex turns that carry no `thread_settings_applied`, from T3's database.
    private func resolveTiers(_ conn: SQLiteConnection, _ rates: ModelRates) throws {
        let find = try conn.prepare("SELECT id, session_id, tier_turn, model, rate_model, input, cache_read, cache_write, cache_write_1h, output, reported_cost FROM usage WHERE tier_turn IS NOT NULL AND session_id IS NOT NULL")
        struct Pending { let id, session, turn, model: String; let rateModel: String?; let t: [Int64]; let reported: Double? }
        var pending: [Pending] = []
        while sqlite3_step(find) == SQLITE_ROW {
            func t(_ i: Int32) -> String? { sqlite3_column_text(find, i).map { String(cString: $0) } }
            pending.append(Pending(id: t(0)!, session: t(1)!, turn: t(2)!, model: t(3) ?? "", rateModel: t(4),
                                   t: (5...9).map { sqlite3_column_int64(find, Int32($0)) },
                                   reported: sqlite3_column_type(find, 10) == SQLITE_NULL ? nil : sqlite3_column_double(find, 10)))
        }
        sqlite3_finalize(find)
        guard !pending.isEmpty else { return }
        // Only ask T3 again when its database changed or the set of unresolved rows did.
        func signature(_ rows: [Pending]) -> String {
            Self.digest([CodexTierResolver.dbStamp()] + rows.map(\.id).sorted())
        }
        if try conn.scalarText("SELECT value FROM meta WHERE key='tier_sig'") == signature(pending) { return }
        let resolved = CodexTierResolver.resolve(Set(pending.map { CodexTierResolver.Request(session: $0.session, turn: $0.turn, model: $0.model) }).sorted { $0.turn < $1.turn })
        let remaining = pending.filter { resolved[CodexTierResolver.Request(session: $0.session, turn: $0.turn, model: $0.model)] == nil }
        let sig = signature(remaining)
        guard !resolved.isEmpty else {
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('tier_sig', '\(sig)')")
            return
        }
        let update = try conn.prepare("UPDATE usage SET speed=?, tier_turn=NULL, cost_usd=? WHERE id=?")
        defer { sqlite3_finalize(update) }
        try conn.exec("BEGIN")
        do {
            for p in pending {
                guard let speed = resolved[CodexTierResolver.Request(session: p.session, turn: p.turn, model: p.model)] else { continue }
                let cost = rates.cost(model: p.model, rateModel: p.rateModel, speed: speed, uncached: p.t[0], cached: p.t[1],
                                      cacheCreation: p.t[2], cacheCreation1h: p.t[3], output: p.t[4], reported: p.reported)
                bindText(update, 1, speed.rawValue); sqlite3_bind_double(update, 2, cost); bindText(update, 3, p.id)
                try conn.run(update)
            }
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('tier_sig', '\(sig)')")
            try conn.exec("COMMIT")
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    /// Recomputes every stored cost when the rate table (or T3's price overrides) changed since the last import.
    private func reprice(_ conn: SQLiteConnection, _ rates: ModelRates) throws {
        if try conn.scalarText("SELECT value FROM meta WHERE key='rates_hash'") == rates.hash { return }
        // An unusable table (offline, no cache) must not zero out costs that were priced earlier. Rows imported now
        // are unpriced, so forget the stored hash: the next run with real rates re-prices everything.
        if rates.table.isEmpty {
            try conn.exec("DELETE FROM meta WHERE key='rates_hash'")
            return
        }
        let find = try conn.prepare("SELECT id, model, rate_model, speed, input, cache_read, cache_write, cache_write_1h, output, reported_cost, cost_usd FROM usage")
        let update = try conn.prepare("UPDATE usage SET cost_usd=? WHERE id=?")
        defer { sqlite3_finalize(update) }
        var changes: [(String, Double)] = []
        while sqlite3_step(find) == SQLITE_ROW {
            func t(_ i: Int32) -> String? { sqlite3_column_text(find, i).map { String(cString: $0) } }
            let cost = rates.cost(
                model: t(1) ?? "", rateModel: t(2), speed: Speed(rawValue: t(3) ?? "") ?? .standard,
                uncached: sqlite3_column_int64(find, 4), cached: sqlite3_column_int64(find, 5),
                cacheCreation: sqlite3_column_int64(find, 6), cacheCreation1h: sqlite3_column_int64(find, 7),
                output: sqlite3_column_int64(find, 8),
                reported: sqlite3_column_type(find, 9) == SQLITE_NULL ? nil : sqlite3_column_double(find, 9))
            if cost != sqlite3_column_double(find, 10) { changes.append((t(0)!, cost)) }
        }
        sqlite3_finalize(find)
        try conn.exec("BEGIN")
        do {
            for (id, cost) in changes {
                sqlite3_bind_double(update, 1, cost); bindText(update, 2, id)
                try conn.run(update)
            }
            try conn.exec("INSERT OR REPLACE INTO meta VALUES ('rates_hash', '\(rates.hash)')")
            try conn.exec("COMMIT")
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    // MARK: - Helpers

    private static func digest(_ parts: [String]) -> String {
        var h = SHA256()
        for p in parts { h.update(data: Data(p.utf8)); h.update(data: Data([0])) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func knownFiles(_ conn: SQLiteConnection) throws -> [String: (Int64, Double)] {
        let s = try conn.prepare("SELECT path, size, mtime FROM files")
        defer { sqlite3_finalize(s) }
        var out: [String: (Int64, Double)] = [:]
        while sqlite3_step(s) == SQLITE_ROW, let c = sqlite3_column_text(s, 0) {
            out[String(cString: c)] = (sqlite3_column_int64(s, 1), sqlite3_column_double(s, 2))
        }
        return out
    }

    private static func fileStat(_ path: String) -> (Int64, Double)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (Int64(st.st_size), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Every `*.jsonl` below `root`, hidden directories included (T3 walks them too).
    private static func discover(_ root: String, kind: Job.Kind) -> [Job] {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil) else { return [] }
        var out: [Job] = []
        for case let url as URL in e where url.pathExtension == "jsonl" {
            guard let (size, mtime) = fileStat(url.path) else { continue }
            out.append(Job(path: url.path, size: size, mtime: mtime, kind: kind))
        }
        return out
    }

    /// Antigravity conversation `.db` files; fingerprint includes `-wal` so live turns trigger re-import.
    private static func discoverAntigravity(home: String) -> [Job] {
        var seen = Set<String>()
        var out: [Job] = []
        for dir in AntigravityUsage.conversationDirectories(home: home) {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for case let url as URL in e where url.pathExtension == "db" {
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                let canonical = url.resolvingSymlinksInPath().path
                guard seen.insert(canonical).inserted, let (size, mtime) = fileStat(canonical) else { continue }
                let wal = fileStat(canonical + "-wal")
                out.append(Job(path: canonical, size: size + (wal?.0 ?? 0), mtime: max(mtime, wal?.1 ?? 0), kind: .antigravity))
            }
        }
        return out
    }

    /// T3's Cursor account cache (`usage-cursor-account-cache-v2.json`), if present.
    private static func t3CursorCache(in dir: String) -> Job? {
        let p = dir + "/usage-cursor-account-cache-v2.json"
        return fileStat(p).map { Job(path: p, size: $0.0, mtime: $0.1, kind: .claude) }
    }

    /// T3 scan caches, newest format first.
    private static func t3Caches(in dir: String) -> [Job] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasPrefix("usage-scan-cache") && $0.hasSuffix(".json") }
            .sorted { (t3CacheVersion($0), $0) > (t3CacheVersion($1), $1) }
            .compactMap { n -> Job? in
                let p = dir + "/" + n
                return fileStat(p).map { Job(path: p, size: $0.0, mtime: $0.1, kind: .claude) }
            }
    }

    private static func recordFile(_ s: OpaquePointer, _ path: String, _ size: Int64, _ mtime: Double,
                                   _ conn: SQLiteConnection) throws {
        bindText(s, 1, path)
        sqlite3_bind_int64(s, 2, size)
        sqlite3_bind_double(s, 3, mtime)
        try conn.run(s)
    }

    private static func bind(_ s: OpaquePointer, _ r: UsageRow) throws {
        bindText(s, 1, r.id); bindText(s, 2, r.provider); bindText(s, 3, r.model)
        sqlite3_bind_int64(s, 4, r.tsMs); bindText(s, 5, r.ts); bindText(s, 6, r.day)
        bindText(s, 7, r.session); bindText(s, 8, r.project)
        sqlite3_bind_int64(s, 9, r.totals.uncached); sqlite3_bind_int64(s, 10, r.totals.cached)
        sqlite3_bind_int64(s, 11, r.totals.cacheCreation); sqlite3_bind_int64(s, 12, r.totals.output)
        sqlite3_bind_int64(s, 13, r.totals.reasoning); bindText(s, 14, r.speed.rawValue)
        if let c = r.reportedCost { sqlite3_bind_double(s, 15, c) } else { sqlite3_bind_null(s, 15) }
        bindText(s, 16, r.rateModel); bindText(s, 17, r.tierTurn)
        sqlite3_bind_double(s, 18, r.cost); bindText(s, 19, r.origin); bindText(s, 20, r.source)
        sqlite3_bind_int64(s, 21, r.totals.cacheCreation1h)
    }
}

/// Groups several files into one transaction.
private final class Batch {
    private let conn: SQLiteConnection
    private var pending = 0
    init(_ conn: SQLiteConnection) { self.conn = conn }
    func open() throws { if pending == 0 { try conn.exec("BEGIN"); pending = 1 } }
    func fileDone() throws { pending += 1; if pending > 40 { try commit() } }
    func commit() throws { if pending > 0 { try conn.exec("COMMIT"); pending = 0 } }
}
