//! App state and its refresh schedule, a port of `AppModel.swift`. The panel gets the whole state
//! as one `Snapshot` on every change; the taskbar widget gets its entries.

use burn_core::accounts::{AccountCache, AccountId, AccountSettings, AccountSnapshot, AccountSource, LimitState};
use burn_core::bar::{self, BarConfig, BarGauge, BarTone};
use burn_core::database::UsageDatabase;
use burn_core::settings::{Settings, pick_windows};
use burn_core::shelf::{Shelf, ShelfItem};
use burn_core::theme::{Loaded, ResolvedTheme, ThemeDirs, ThemeState};
use burn_core::{LimitsError, Paths, Period, ProviderId, UsageSummary, importer, limits};
use serde::Serialize;
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

const LIMITS_EVERY: Duration = Duration::from_secs(120);
/// The taskbar only shows limits; opening the panel already syncs if usage is >60s old.
/// Syncing every 30 min in the background keeps logs archived before CLIs prune them at 6x lower cost.
const SYNC_EVERY: Duration = Duration::from_secs(1800);
/// Opening the panel refreshes what's older than this.
const LIMITS_STALE_ON_OPEN: Duration = Duration::from_secs(30);
const SYNC_STALE_ON_OPEN: Duration = Duration::from_secs(60);
/// Screenshots past their retention go within the hour.
const PRUNE_EVERY: Duration = Duration::from_secs(3600);
/// Cap scheduler sleep so sleep/resume cycles catch up promptly without 1 Hz polling.
const SCHEDULER_MAX_SLEEP: Duration = Duration::from_secs(30);

/// Everything the panel shows.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub connected: Vec<ProviderId>,
    pub limits: BTreeMap<ProviderId, LimitState>,
    pub accounts: BTreeMap<AccountId, AccountSnapshot>,
    pub usage: Option<UsageSummary>,
    pub usage_error: Option<String>,
    pub period: Period,
    /// Epoch ms of the last finished import.
    pub last_sync: Option<i64>,
    pub syncing: bool,
    /// Percent of the running import, only while one runs.
    pub import_percent: Option<u32>,
    /// False until at least one usage record exists.
    pub has_usage: bool,
    pub settings: Settings,
    /// Whether Windows starts Burn at login (the Run key, not a setting of our own).
    pub launch_at_login: bool,
    pub version: &'static str,
    /// Saved screenshots, newest first.
    pub shelf: Vec<ShelfItem>,
    /// Version of a newer release, when there is one.
    pub update: Option<String>,
    /// The update is downloading and installing.
    pub updating: bool,
    /// The active theme and the available ones, as the panel's CSS needs them.
    pub theme: ThemeState,
    /// What the taskbar widget shows now, for the preview in Settings.
    pub widget: Vec<WidgetEntry>,
    /// What each custom widget entry would show, ignoring "only when low", by entry id.
    pub bar_preview: BTreeMap<String, BarPreview>,
    /// Last cached CLIProxyAPI status for grid widgets (never probes on snapshot read).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proxy: Option<crate::proxy::View>,
}

/// One custom widget entry as Settings describes it.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BarPreview {
    pub account_id: AccountId,
    pub provider: ProviderId,
    pub name: Option<String>,
    pub window_label: String,
    pub percent: f64,
    pub stale: bool,
}

/// One entry in the taskbar widget.
#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WidgetEntry {
    pub provider: ProviderId,
    pub used: f64,
    pub resets_at: Option<i64>,
    /// Drawn with the provider's logo.
    pub logo: bool,
    /// A provider's second and later windows, drawn right after the first as "/ 53%".
    pub sub: bool,
    pub name: Option<String>,
    pub percent: bool,
    pub gauge: BarGauge,
    pub tone: BarTone,
    /// The number is from an earlier read.
    pub stale: bool,
    /// A divider goes before it.
    pub divider: bool,
}

impl WidgetEntry {
    /// The built-in widget: a provider's window with its logo and number.
    fn provider(provider: ProviderId, used: f64, resets_at: Option<i64>, first: bool) -> WidgetEntry {
        WidgetEntry {
            provider,
            used,
            resets_at,
            logo: first,
            sub: !first,
            name: None,
            percent: true,
            gauge: BarGauge::None,
            tone: BarTone::System,
            stale: false,
            divider: false,
        }
    }

    fn reading(r: bar::BarReading) -> WidgetEntry {
        WidgetEntry {
            provider: r.provider,
            used: r.percent,
            resets_at: r.resets_at,
            logo: r.look.icon,
            sub: false,
            name: if r.look.name { r.name.map(|n| n.chars().take(NAME_LIMIT).collect()) } else { None },
            percent: r.look.percent,
            gauge: r.look.gauge,
            tone: r.look.tone,
            stale: r.stale,
            divider: r.starts_group,
        }
    }
}

/// Characters of an account name the widget shows, as on the Mac.
const NAME_LIMIT: usize = 12;

struct State {
    /// Account fields are projected from the cache when taking a snapshot.
    snap: Snapshot,
    accounts: AccountCache,
    synced_at: Option<Instant>,
    /// Calendar hour + local offset of the last loaded usage summary, to skip unchanged reloads.
    usage_bucket_key: Option<(i32, u32, u32, u32, i32)>,
    usage_read_generation: u64,
}

/// Called after every change, from whichever thread made it.
pub type Listener = Box<dyn Fn(&Snapshot) + Send + Sync>;
/// Reads the last cached CLIProxyAPI status without network I/O.
pub type ProxyReader = Box<dyn Fn() -> crate::proxy::View + Send + Sync>;

pub struct Model {
    paths: Paths,
    account_sources: Vec<AccountSource>,
    state: Mutex<State>,
    /// Captures run one after another so file names and the repeat check never race.
    shelf: Mutex<Shelf>,
    shelf_dir: std::path::PathBuf,
    listener: Mutex<Option<Listener>>,
    proxy_reader: Mutex<Option<ProxyReader>>,
}

impl Model {
    pub fn with_account_sources(paths: Paths, additional_sources: Vec<AccountSource>) -> Arc<Model> {
        let settings = Settings::load(&settings_path(&paths));
        let mut ids = std::collections::HashSet::new();
        let account_sources = ProviderId::ALL
            .into_iter()
            .map(|provider| limits::local_account_source(provider, paths.clone()))
            .chain(additional_sources)
            .filter(|source| !source.id.is_empty() && ids.insert(source.id.clone()))
            .collect();
        Arc::new(Model {
            state: Mutex::new(State {
                snap: Snapshot {
                    connected: Vec::new(),
                    limits: BTreeMap::new(),
                    accounts: BTreeMap::new(),
                    usage: None,
                    usage_error: None,
                    period: Period::All,
                    last_sync: None,
                    syncing: false,
                    import_percent: None,
                    has_usage: true,
                    settings,
                    launch_at_login: false,
                    version: env!("CARGO_PKG_VERSION"),
                    shelf: Vec::new(),
                    update: None,
                    updating: false,
                    theme: built_in_theme(&paths),
                    widget: Vec::new(),
                    bar_preview: BTreeMap::new(),
                    proxy: None,
                },
                accounts: AccountCache::default(),
                synced_at: None,
                usage_bucket_key: None,
                usage_read_generation: 0,
            }),
            shelf_dir: Shelf::new(&paths.data_dir).dir().to_path_buf(),
            shelf: Mutex::new(Shelf::new(&paths.data_dir)),
            paths,
            account_sources,
            listener: Mutex::new(None),
            proxy_reader: Mutex::new(None),
        })
    }

    pub fn set_listener(&self, l: Listener) {
        *lock(&self.listener) = Some(l);
    }

    pub fn set_proxy_reader(&self, reader: ProxyReader) {
        *lock(&self.proxy_reader) = Some(reader);
    }

    pub fn snapshot(&self) -> Snapshot {
        let state = lock(&self.state);
        let mut snap = state.snap.clone();
        snap.accounts = state.accounts.snapshots().clone();
        snap.widget = widget_entries(&state);
        let now = chrono::Utc::now().timestamp_millis();
        let (bar, accounts) = (&snap.settings.bar, &snap.settings.account_settings);
        snap.bar_preview = bar
            .items
            .iter()
            .filter_map(|item| {
                let r = bar::preview(item, bar, state.accounts.snapshots(), accounts, now)?;
                let preview = BarPreview {
                    account_id: r.account_id,
                    provider: r.provider,
                    name: r.name,
                    window_label: r.window_label,
                    percent: r.percent,
                    stale: r.stale,
                };
                Some((item.id.clone(), preview))
            })
            .collect();
        for provider in ProviderId::ALL {
            if let Some(limits) = state.accounts.local(provider) {
                snap.connected.push(provider);
                snap.limits.insert(provider, limits.clone());
            }
        }
        drop(state);
        snap.proxy = lock(&self.proxy_reader).as_ref().map(|reader| reader());
        snap
    }

    pub(crate) fn changed(&self) {
        if let Some(l) = lock(&self.listener).as_ref() {
            l(&self.snapshot());
        }
    }

    /// Loads what's on disk, then keeps limits and usage fresh in the background.
    pub fn start(self: &Arc<Self>) {
        let m = self.clone();
        std::thread::Builder::new()
            .name("burn-scheduler".into())
            .spawn(move || {
                m.load_shelf();
                m.load_usage();
                m.refresh_limits(Duration::ZERO);
                m.sync();
                let mut next_limits = Instant::now() + LIMITS_EVERY;
                let mut next_sync = Instant::now() + SYNC_EVERY;
                let mut next_prune = Instant::now() + PRUNE_EVERY;
                loop {
                    let now = Instant::now();
                    if now >= next_limits {
                        next_limits = now + LIMITS_EVERY;
                        m.refresh_limits(Duration::ZERO);
                    }
                    if now >= next_sync {
                        next_sync = now + SYNC_EVERY;
                        m.sync();
                    }
                    if now >= next_prune {
                        next_prune = now + PRUNE_EVERY;
                        m.load_shelf();
                    }
                    let next_wake = next_limits.min(next_sync).min(next_prune);
                    let sleep_for = next_wake.saturating_duration_since(Instant::now()).min(SCHEDULER_MAX_SLEEP);
                    std::thread::sleep(sleep_for.max(Duration::from_secs(1)));
                }
            })
            .expect("scheduler thread");
    }

    /// The panel opened: refresh whatever is getting old.
    pub fn panel_opened(self: &Arc<Self>) {
        self.refresh_limits(LIMITS_STALE_ON_OPEN);
        let sync_stale = lock(&self.state).synced_at.is_none_or(|t| t.elapsed() > SYNC_STALE_ON_OPEN);
        if sync_stale {
            let m = self.clone();
            std::thread::spawn(move || m.sync());
        }
    }

    pub fn set_period(self: &Arc<Self>, period: Period) {
        {
            let mut s = lock(&self.state);
            if s.snap.period == period {
                return;
            }
            s.snap.period = period;
        }
        let m = self.clone();
        std::thread::spawn(move || m.load_usage());
    }

    /// Replaces the settings, saves them and tells everyone.
    pub fn set_settings(self: &Arc<Self>, mut settings: Settings) {
        let retention_changed = {
            let mut s = lock(&self.state);
            // Legacy edits send a whole snapshot, possibly older than an account settings or widget edit.
            settings.account_settings = s.snap.settings.account_settings.clone();
            settings.bar = s.snap.settings.bar.clone();
            if s.snap.settings == settings {
                return;
            }
            let changed = s.snap.settings.shelf_retention_days != settings.shelf_retention_days;
            if let Err(e) = settings.save(&settings_path(&self.paths)) {
                crate::log!("saving settings failed: {e}");
            }
            s.snap.settings = settings;
            changed
        };
        if retention_changed {
            let m = self.clone();
            std::thread::spawn(move || m.load_shelf());
        }
        self.changed();
    }

    pub fn set_account_settings(&self, mut account_settings: AccountSettings) -> std::io::Result<()> {
        account_settings.normalize();
        {
            let mut s = lock(&self.state);
            if s.snap.settings.account_settings == account_settings {
                return Ok(());
            }
            let mut settings = s.snap.settings.clone();
            settings.account_settings = account_settings;
            settings.save(&settings_path(&self.paths))?;
            s.snap.settings = settings;
        }
        self.changed();
        Ok(())
    }

    /// The user's own widget, saved on its own so a settings edit in flight can't undo it.
    pub fn set_bar_config(&self, config: BarConfig) -> std::io::Result<()> {
        {
            let mut s = lock(&self.state);
            if s.snap.settings.bar == config {
                return Ok(());
            }
            let mut settings = s.snap.settings.clone();
            settings.bar = config;
            settings.save(&settings_path(&self.paths))?;
            s.snap.settings = settings;
        }
        self.changed();
        Ok(())
    }

    // ---- Shelf -----------------------------------------------------------------------------

    pub fn shelf_dir(&self) -> &std::path::Path {
        &self.shelf_dir
    }

    /// Publishes the shelf's list while still holding the shelf lock, so a slower writer can't
    /// replace a newer list with an older one.
    fn publish_shelf(&self, items: Vec<ShelfItem>) {
        lock(&self.state).snap.shelf = items;
    }

    /// Loads the shelf, drops what's past retention and makes missing previews. Blocking.
    pub fn load_shelf(&self) {
        let days = lock(&self.state).snap.settings.shelf_retention_days;
        {
            let mut shelf = lock(&self.shelf);
            let items = shelf.prune(days, std::time::SystemTime::now());
            shelf.ensure_thumbs();
            self.publish_shelf(items);
        }
        self.changed();
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    /// Keeps a copied image (PNG bytes). Blocking: hashes, writes the file and its preview.
    pub fn capture(&self, png: &[u8]) {
        let days = lock(&self.state).snap.settings.shelf_retention_days;
        {
            let mut shelf = lock(&self.shelf);
            match shelf.save(png, std::time::SystemTime::now()) {
                Ok(Some(_)) => {}
                Ok(None) => return,
                Err(e) => {
                    crate::log!("saving a copied image failed: {e}");
                    return;
                }
            }
            self.publish_shelf(shelf.prune(days, std::time::SystemTime::now()));
        }
        self.changed();
    }

    pub fn delete_shelf(&self, paths: Option<&[std::path::PathBuf]>) {
        {
            let mut shelf = lock(&self.shelf);
            match paths {
                Some(p) => shelf.delete(p),
                None => shelf.clear(),
            }
            self.publish_shelf(shelf.items());
        }
        self.changed();
    }

    pub fn set_update(&self, version: Option<String>) {
        lock(&self.state).snap.update = version;
        self.changed();
    }

    pub fn set_theme(&self, theme: ThemeState) {
        lock(&self.state).snap.theme = theme;
        self.changed();
    }

    pub fn set_updating(&self, on: bool) {
        lock(&self.state).snap.updating = on;
        self.changed();
    }

    /// A summary of `period` straight from the store (the snapshot may still hold the previous one).
    pub fn usage_for(&self, period: Period) -> Option<UsageSummary> {
        UsageDatabase::new(self.paths.db_path()).summary(period).ok()
    }

    pub fn set_launch_at_login(&self, on: bool) {
        lock(&self.state).snap.launch_at_login = on;
        self.changed();
    }

    /// What the taskbar widget shows. Reads only the account cache.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn widget_entries(&self) -> Vec<WidgetEntry> {
        widget_entries(&lock(&self.state))
    }

    // ---- Limits ----------------------------------------------------------------------------

    fn refresh_limits(self: &Arc<Self>, stale_after: Duration) {
        for source in &self.account_sources {
            self.refresh_source(source, stale_after);
        }
    }

    pub fn refresh_account_source(self: &Arc<Self>, id: &str) {
        if let Some(source) = self.account_sources.iter().find(|source| source.id == id) {
            self.refresh_source(source, Duration::ZERO);
        }
    }

    fn refresh_source(self: &Arc<Self>, source: &AccountSource, stale_after: Duration) {
        if !lock(&self.state).accounts.begin_discovery(&source.id, stale_after) {
            return;
        }
        let source = source.clone();
        let model = self.clone();
        std::thread::spawn(move || {
            let is_proxy = source.id == crate::proxy::SOURCE;
            let before_proxy = if is_proxy { lock(&model.proxy_reader).as_ref().map(|r| r()) } else { None };
            let discovered = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| (source.discover)()))
                .unwrap_or(Err(LimitsError::BadResponse));
            let (changed, reads) = lock(&model.state).accounts.finish_discovery(&source.id, discovered);
            let proxy_changed = is_proxy && before_proxy != lock(&model.proxy_reader).as_ref().map(|r| r());
            if changed || proxy_changed {
                model.changed();
            }
            for read in reads {
                let model = model.clone();
                std::thread::spawn(move || {
                    let result = read.run();
                    let changed = lock(&model.state).accounts.finish_read(result);
                    if changed {
                        model.changed();
                    }
                });
            }
        });
    }

    // ---- Usage -----------------------------------------------------------------------------

    fn sync(self: &Arc<Self>) {
        {
            let mut s = lock(&self.state);
            if s.snap.syncing {
                return;
            }
            s.snap.syncing = true;
        }
        self.changed();
        let last_progress_emit = Mutex::new(None::<Instant>);
        let progress = |p: importer::ImportProgress| {
            if p.total == 0 {
                return;
            }
            let pct = (p.done * 100 / p.total) as u32;
            let should_emit = {
                let mut last = lock(&last_progress_emit);
                if pct < 100 && last.is_some_and(|t| t.elapsed() < Duration::from_millis(250)) {
                    false
                } else {
                    *last = Some(Instant::now());
                    true
                }
            };
            if !should_emit {
                return;
            }
            let changed = {
                let mut s = lock(&self.state);
                let changed = s.snap.import_percent != Some(pct);
                s.snap.import_percent = Some(pct);
                changed
            };
            if changed {
                self.changed();
            }
        };
        let started = Instant::now();
        let mut db_changed = true;
        match importer::run_fast(&self.paths, &progress) {
            Ok(r) => {
                db_changed = r.changed;
                if r.parsed_files > 0 {
                    crate::log!(
                        "import: {} files in {:.2} s (changed={})",
                        r.parsed_files,
                        started.elapsed().as_secs_f64(),
                        r.changed
                    );
                }
                let mut s = lock(&self.state);
                s.snap.last_sync = Some(chrono::Utc::now().timestamp_millis());
                s.synced_at = Some(Instant::now());
            }
            Err(e) => crate::log!("import failed: {e:#}"),
        }
        let needs_reload = {
            let mut s = lock(&self.state);
            s.snap.syncing = false;
            s.snap.import_percent = None;
            db_changed
                || s.snap.usage.is_none()
                || s.snap.usage_error.is_some()
                || s.usage_bucket_key != Some(current_bucket_key())
        };
        if needs_reload {
            self.load_usage();
        } else {
            self.changed();
        }
    }

    fn load_usage(&self) {
        let (period, generation) = {
            let mut s = lock(&self.state);
            s.usage_read_generation += 1;
            (s.snap.period, s.usage_read_generation)
        };
        let bucket_key = current_bucket_key();
        let db = UsageDatabase::new(self.paths.db_path());
        let result = db.summary(period);
        let any = db.has_any_usage().unwrap_or(false);
        {
            let mut s = lock(&self.state);
            // A newer read may already include an import committed during this scan.
            if s.snap.period != period || s.usage_read_generation != generation {
                return;
            }
            s.snap.has_usage = any;
            match result {
                Ok(u) => {
                    s.snap.usage = Some(u);
                    s.snap.usage_error = None;
                    s.usage_bucket_key = Some(bucket_key);
                }
                Err(e) => s.snap.usage_error = Some(format!("{e:#}")),
            }
        }
        self.changed();
    }
}

fn current_bucket_key() -> (i32, u32, u32, u32, i32) {
    use chrono::{Datelike, Local, Timelike};
    let now = Local::now();
    (now.year(), now.month(), now.day(), now.hour(), now.offset().local_minus_utc())
}

/// The user's own entries once customized, else each connected provider's chosen window.
fn widget_entries(s: &State) -> Vec<WidgetEntry> {
    let snap = &s.snap;
    if snap.settings.bar.customized {
        let now = chrono::Utc::now().timestamp_millis();
        return bar::resolve(&snap.settings.bar, s.accounts.snapshots(), &snap.settings.account_settings, now)
            .into_iter()
            .map(WidgetEntry::reading)
            .collect();
    }
    ProviderId::ALL
        .into_iter()
        .filter(|p| snap.settings.shows_in_widget(*p))
        .flat_map(|p| {
            let Some(limits) = s.accounts.local(p).and_then(LimitState::limits) else {
                return Vec::new();
            };
            let choices = snap.settings.widget_window_list(p);
            let shown = pick_windows(&choices, limits);
            shown.iter().enumerate().map(|(i, w)| WidgetEntry::provider(p, w.percent, w.resets_at, i == 0)).collect()
        })
        .collect()
}

/// The built-in look, until the themes folder has been read.
fn built_in_theme(paths: &Paths) -> ThemeState {
    let loaded = Loaded {
        theme: ResolvedTheme::standard(),
        available: Vec::new(),
        selected: None,
        issues: Vec::new(),
        diagnostics: Vec::new(),
        theme_dir: None,
    };
    loaded.state(&ThemeDirs { user: paths.themes_dir(), built_in: None })
}

fn settings_path(paths: &Paths) -> std::path::PathBuf {
    paths.data_dir.join("settings.json")
}

/// A poisoned lock only means another thread panicked mid-update; the data is still usable.
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use burn_core::ProviderLimits;
    use burn_core::accounts::{Account, AccountGroup, DiscoveredAccount};
    use burn_core::bar::{BarItem, BarLook};
    use std::sync::mpsc;

    fn test_paths(name: &str) -> Paths {
        let root = std::env::temp_dir().join(format!("burn-accounts-{name}-{}", std::process::id()));
        Paths::with_home(&root, root.join("data"))
    }

    #[test]
    fn publishes_accounts_as_they_finish() {
        let (release, wait) = mpsc::channel();
        let wait = Arc::new(Mutex::new(Some(wait)));
        let source = AccountSource {
            id: "fixture".into(),
            discover: Arc::new(move || {
                let wait = lock(&wait).take().unwrap();
                let limits = || {
                    Ok(ProviderLimits { provider: ProviderId::Codex, plan: None, windows: Vec::new(), fetched_at: 1 })
                };
                Ok(vec![
                    DiscoveredAccount {
                        provider: ProviderId::Codex,
                        key: "slow".into(),
                        label: None,
                        last_used_at: None,
                        fetch: Box::new(move || {
                            let _ = wait.recv_timeout(Duration::from_secs(5));
                            limits()
                        }),
                    },
                    DiscoveredAccount {
                        provider: ProviderId::Codex,
                        key: "fast".into(),
                        label: None,
                        last_used_at: None,
                        fetch: Box::new(limits),
                    },
                ])
            }),
        };
        let model = Model::with_account_sources(test_paths("publish"), vec![source]);
        let (publish, published) = mpsc::channel();
        let fast = Account::id("fixture", ProviderId::Codex, "fast");
        model.set_listener(Box::new(move |snapshot| {
            if matches!(snapshot.accounts.get(&fast).map(|s| &s.state), Some(LimitState::Loaded { .. })) {
                let _ = publish.send(snapshot.clone());
            }
        }));
        model.refresh_limits(Duration::ZERO);
        let snapshot = published.recv_timeout(Duration::from_secs(3)).unwrap();
        let slow = Account::id("fixture", ProviderId::Codex, "slow");
        assert!(matches!(snapshot.accounts[&slow].state, LimitState::Loading));
        assert!(snapshot.connected.is_empty());
        release.send(()).unwrap();
        let snapshot = published.recv_timeout(Duration::from_secs(3)).unwrap();
        assert!(matches!(snapshot.accounts[&slow].state, LimitState::Loaded { .. }));
    }

    /// Two Codex accounts with different windows, one read two hours ago, and a third that is offline.
    fn codex_fixture() -> AccountSource {
        AccountSource {
            id: "fixture".into(),
            discover: Arc::new(|| {
                let now = chrono::Utc::now().timestamp_millis();
                let limits = |age: i64, windows: &[(&str, f64)]| ProviderLimits {
                    provider: ProviderId::Codex,
                    plan: None,
                    windows: windows
                        .iter()
                        .map(|(id, p)| burn_core::LimitWindow {
                            id: (*id).into(),
                            label: (*id).into(),
                            percent: *p,
                            resets_at: None,
                            minor: false,
                        })
                        .collect(),
                    fetched_at: now - age,
                };
                let team = limits(0, &[("5h", 22.0), ("week", 47.0)]);
                let side = limits(2 * 3600 * 1000, &[("week", 86.0)]);
                type Fetch = Box<dyn FnOnce() -> Result<ProviderLimits, LimitsError> + Send>;
                let account = |key: &str, label: &str, fetch: Fetch| DiscoveredAccount {
                    provider: ProviderId::Codex,
                    key: key.into(),
                    label: Some(label.into()),
                    last_used_at: None,
                    fetch,
                };
                Ok(vec![
                    account("team", "Team", Box::new(move || Ok(team))),
                    account("side", "Side", Box::new(move || Ok(side))),
                    account("old", "Old", Box::new(|| Err(LimitsError::Http(503)))),
                ])
            }),
        }
    }

    #[test]
    fn the_custom_widget_reads_cached_accounts_and_survives_legacy_edits() {
        let paths = test_paths("bar");
        let model = Model::with_account_sources(paths.clone(), vec![codex_fixture()]);
        let (publish, published) = mpsc::channel();
        model.set_listener(Box::new(move |snapshot| {
            let settled = snapshot.accounts.values().filter(|s| s.account.source_id == "fixture");
            if settled.clone().count() == 3 && settled.into_iter().all(|s| !matches!(s.state, LimitState::Loading)) {
                let _ = publish.send(());
            }
        }));
        model.refresh_limits(Duration::ZERO);
        published.recv_timeout(Duration::from_secs(3)).unwrap();
        // Not customized: the built-in widget, which only follows the signed-in local providers.
        assert!(model.widget_entries().is_empty());
        let old_settings = model.snapshot().settings;

        let id = |key: &str| Account::id("fixture", ProviderId::Codex, key);
        let item = |key: &str, window: &str| BarItem {
            account: Some(id(key)),
            provider: Some(ProviderId::Codex),
            window: window.into(),
            ..BarItem::new(key)
        };
        let mut account_settings = AccountSettings {
            groups: vec![AccountGroup {
                id: "work".into(),
                name: "Work".into(),
                account_ids: vec![id("team"), id("side"), id("old")],
                layout: Default::default(),
                color: None,
                icon: None,
            }],
            ..Default::default()
        };
        model.set_account_settings(account_settings.clone()).unwrap();
        let mut follow = BarItem { group: Some("work".into()), starts_group: true, ..BarItem::new("most") };
        follow.look = Some(BarLook { gauge: BarGauge::Ring, name: true, ..BarLook::default() });
        let config = BarConfig {
            customized: true,
            items: vec![item("team", "5h"), item("side", "5h"), item("old", "highest"), follow],
            ..BarConfig::default()
        };
        model.set_bar_config(config.clone()).unwrap();
        let entries = model.widget_entries();
        let summary: Vec<_> = entries.iter().map(|e| (e.used, e.stale, e.divider, e.gauge)).collect();
        assert_eq!(
            summary,
            [
                (22.0, false, false, BarGauge::None),
                // Only a weekly window, two hours old: shown faded, not dropped.
                (86.0, true, false, BarGauge::None),
                // The most used fresh account, Team's week, after a divider.
                (47.0, false, true, BarGauge::Ring),
            ]
        );
        assert_eq!(entries[2].name.as_deref(), Some("Team"));
        // Settings sees the same entries, and why each one shows or not.
        let snap = model.snapshot();
        assert_eq!(snap.widget, entries);
        assert_eq!(snap.bar_preview["side"].window_label, "week");
        assert!(snap.bar_preview["side"].stale);
        assert!(!snap.bar_preview.contains_key("old"));

        // Renaming keeps the saved group reference; a membership edit redraws its bar entry.
        account_settings.groups[0].name = "Renamed team".into();
        account_settings.groups[0].account_ids = vec![id("side"), id("old")];
        model.set_account_settings(account_settings.clone()).unwrap();
        assert_eq!(model.snapshot().bar_preview["most"].account_id, id("side"));
        assert_eq!(model.widget_entries()[2].used, 86.0);

        // An edit from a panel that still had the old settings keeps the widget.
        let mut legacy = old_settings;
        legacy.tray_only = true;
        model.set_settings(legacy);
        let restored = Settings::load(&settings_path(&paths));
        std::fs::remove_dir_all(&paths.home).unwrap();
        assert!(restored.tray_only);
        assert_eq!(restored.bar, config);
        assert_eq!(restored.account_settings, account_settings);
    }

    #[test]
    fn a_legacy_settings_edit_preserves_groups_saved_since_its_snapshot() {
        let paths = test_paths("settings");
        let model = Model::with_account_sources(paths.clone(), Vec::new());
        let mut old = model.snapshot().settings;
        let account_settings = AccountSettings {
            groups: vec![AccountGroup {
                id: "work".into(),
                name: "Work".into(),
                account_ids: vec![Account::local_id(ProviderId::Codex)],
                layout: Default::default(),
                color: None,
                icon: None,
            }],
            ..Default::default()
        };
        model.set_account_settings(account_settings.clone()).unwrap();
        old.tray_only = true;
        model.set_settings(old);
        let restored = Settings::load(&settings_path(&paths));
        std::fs::remove_dir_all(&paths.home).unwrap();
        assert!(restored.tray_only);
        assert_eq!(restored.account_settings, account_settings);
    }
}
