//! CLIProxyAPI settings and the shared account source. All operations run off the UI thread.

use crate::model::Model;
use burn_core::accounts::{AccountSource, DiscoveredAccount};
#[cfg(windows)]
use burn_core::cliproxy::CredentialManagerStore as Secrets;
#[cfg(not(windows))]
use burn_core::cliproxy::MemorySecretStore as Secrets;
use burn_core::cliproxy::{
    self, Account, CliProxyError, Client, ConfigHint, Endpoint, LoginSession, LoginStatus, Provider, Quota,
    QuotaSource, Routing, RoutingStrategy, SecretStore, Transport, UreqTransport, UserAction,
};
use burn_core::{LimitsError, Paths, ProviderId, ProviderLimits};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{ErrorKind, Read};
use std::net::{SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::State;

pub const SOURCE: &str = "cliproxy";
type ProxyClient = Client<Arc<dyn Transport>, Arc<dyn SecretStore>>;
type Result<T> = std::result::Result<T, String>;
type Clock = Arc<dyn Fn() -> i64 + Send + Sync>;

/// A live limit read costs the proxy an upstream request; one per account per 10 minutes.
const QUOTA_INTERVAL_MS: i64 = 600_000;
/// A failed read (other than a rejected token) is tried again after a minute.
const RETRY_INTERVAL_MS: i64 = 60_000;

#[cfg(windows)]
fn secrets() -> Secrets {
    Secrets
}

#[cfg(not(windows))]
fn secrets() -> Secrets {
    Secrets::default()
}

pub struct Proxy(Mutex<Connection>, Arc<Mutex<View>>, Arc<AtomicBool>);

struct Connection {
    settings: PathBuf,
    endpoint: Option<Endpoint>,
    clients: HashMap<Endpoint, ProxyClient>,
    /// Keyless probes of the public routes.
    transport: Arc<dyn Transport>,
    /// Short probes while a started process comes up.
    readiness: Arc<dyn Transport>,
    management: Arc<dyn Transport>,
    secrets: Arc<dyn SecretStore>,
    accounts: Vec<Account>,
    accounts_checked: Option<Instant>,
    quotas: HashMap<String, QuotaRead>,
    login: Option<(LoginSession, Instant)>,
    login_active: Arc<AtomicBool>,
    process: Option<Child>,
    service: Option<(PathBuf, PathBuf)>,
    cached: Arc<Mutex<View>>,
    /// Wall clock in ms, for cached limits and the proxy's observed headers.
    clock: Clock,
}

/// The last live limits and the last failure of one account, each with when it happened.
#[derive(Default)]
struct QuotaRead {
    live: Option<(Quota, i64)>,
    failure: Option<(CliProxyError, i64)>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountView {
    key: String,
    label: String,
    provider: ProviderId,
    status: String,
    disabled: bool,
    requires_sign_in: bool,
    priority: Option<i64>,
    weight: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct View {
    endpoint: Option<String>,
    status: &'static str,
    message: Option<String>,
    version: Option<String>,
    accounts: Vec<AccountView>,
    other_accounts: usize,
    managed: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct RoutingView {
    strategy: Option<&'static str>,
    affinity: bool,
    ttl: Option<String>,
    etag: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Request {
    Refresh { address: Option<String>, config: Option<PathBuf> },
    StoreKey { key: String },
    ForgetKey,
    Models { key: String },
    Account { key: String, change: AccountChange },
    Routing,
    ChangeRouting { change: RoutingChange, etag: Option<String> },
    StartLogin { provider: String, key: Option<String> },
    PollLogin,
    CancelLogin,
    Start { executable: PathBuf, config: PathBuf },
    Stop,
    Restart,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum AccountChange {
    Enable,
    Disable,
    Delete,
    ResetCooldown,
    ReleaseSessions,
    Priority { priority: Option<i64>, weight: Option<i64> },
}

#[derive(Deserialize)]
#[serde(tag = "kind", content = "value", rename_all = "camelCase")]
pub enum RoutingChange {
    Strategy(String),
    Affinity(bool),
    Ttl(String),
}

impl Proxy {
    pub fn new(paths: &Paths) -> Arc<Self> {
        Self::with_io(
            paths,
            Io {
                probe: Arc::new(UreqTransport::new(Duration::from_secs(2))),
                readiness: Arc::new(UreqTransport::new(Duration::from_millis(250))),
                management: Arc::new(UreqTransport::default()),
                secrets: Arc::new(secrets()),
                clock: Arc::new(|| {
                    std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)
                        .map_or(0, |elapsed| elapsed.as_millis() as i64)
                }),
            },
        )
    }

    fn with_io(paths: &Paths, io: Io) -> Arc<Self> {
        let settings = paths.data_dir.join("cliproxy-endpoint");
        let endpoint = std::fs::read_to_string(&settings).ok().and_then(|raw| Endpoint::parse(&raw));
        let cached = Arc::new(Mutex::new(View {
            endpoint: endpoint.map(|endpoint| endpoint.base_url()),
            status: "notRunning",
            version: None,
            message: None,
            accounts: Vec::new(),
            other_accounts: 0,
            managed: false,
        }));
        let connection = Connection {
            settings,
            endpoint,
            clients: HashMap::new(),
            transport: io.probe,
            readiness: io.readiness,
            management: io.management,
            secrets: io.secrets,
            accounts: Vec::new(),
            accounts_checked: None,
            quotas: HashMap::new(),
            login: None,
            login_active: Arc::new(AtomicBool::new(false)),
            process: None,
            service: None,
            cached: cached.clone(),
            clock: io.clock,
        };
        let login_active = connection.login_active.clone();
        Arc::new(Self(Mutex::new(connection), cached, login_active))
    }

    /// True while an OAuth sign-in flow is awaiting browser completion; keeps WebView2 from suspending mid-login.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn has_active_login(&self) -> bool {
        self.2.load(Ordering::Relaxed)
    }

    /// Returns the last observed proxy status without sending any network request or probing ports.
    pub fn cached_view(&self) -> View {
        self.1.lock().unwrap().clone()
    }

    pub fn source(self: &Arc<Self>) -> AccountSource {
        let proxy = self.clone();
        AccountSource { id: SOURCE.into(), discover: Arc::new(move || proxy.discover()) }
    }

    /// The proxy's accounts for the shared cache. While the saved proxy is down or being looked
    /// for again, this fails, so its accounts keep their last limits, marked stale. They go only
    /// when the proxy stops listing them, the key is forgotten or another proxy is chosen.
    fn discover(self: &Arc<Self>) -> std::result::Result<Vec<DiscoveredAccount>, LimitsError> {
        let mut connection = self.0.lock().unwrap();
        let Some(endpoint) = connection.endpoint else {
            return Ok(Vec::new());
        };
        // Settings already read credentials while checking the connection. Hand that list
        // to the account source on the immediate refresh instead of issuing the same GET.
        if !connection.accounts_checked.take().is_some_and(|checked| checked.elapsed() < Duration::from_secs(5)) {
            // A proxy that did not answer last time is probed without the key first, so a
            // refused or foreign port never receives it.
            let status = connection.cached.lock().unwrap().status;
            if matches!(status, "notRunning" | "error")
                && cliproxy::probe(&endpoint, connection.transport.as_ref()).is_err()
            {
                return Err(limit_error(CliProxyError::NotRunning));
            }
            connection.update_accounts().map_err(limit_error)?;
        }
        Ok(connection
            .accounts
            .iter()
            .filter_map(|account| {
                let provider = provider_id(&account.provider)?;
                let key = account_key(account).to_owned();
                let label = account.label.clone().or_else(|| account.email.clone());
                let account = account.clone();
                let proxy = self.clone();
                Some(DiscoveredAccount {
                    provider,
                    key,
                    label,
                    // The proxy reports token refreshes, not use, so recency stays unknown.
                    last_used_at: None,
                    fetch: Box::new(move || proxy.0.lock().unwrap().quota(endpoint, &account, provider)),
                })
            })
            .collect())
    }
}

impl Connection {
    fn select(&mut self, endpoint: Endpoint) -> Result<()> {
        if self.endpoint != Some(endpoint) {
            let _ = self.cancel_login();
            if let Some(parent) = self.settings.parent() {
                std::fs::create_dir_all(parent).map_err(|_| "Could not save the proxy address")?;
            }
            std::fs::write(&self.settings, endpoint.base_url()).map_err(|_| "Could not save the proxy address")?;
            self.endpoint = Some(endpoint);
            self.accounts.clear();
            self.accounts_checked = None;
            self.quotas.clear();
        }
        Ok(())
    }

    fn client(&mut self) -> std::result::Result<&ProxyClient, CliProxyError> {
        let endpoint = self.endpoint.ok_or(CliProxyError::NotRunning)?;
        Ok(self
            .clients
            .entry(endpoint)
            .or_insert_with(|| Client::new(endpoint, self.management.clone(), self.secrets.clone())))
    }

    fn update_accounts(&mut self) -> std::result::Result<(), CliProxyError> {
        let client = self.client()?;
        if !client.has_management_key() {
            self.accounts.clear();
            self.quotas.clear();
            self.view("needsKey", None, None);
            return Ok(());
        }
        match client.accounts() {
            Ok(accounts) => {
                self.quotas.retain(|key, _| {
                    accounts
                        .iter()
                        .any(|account| account_key(account) == key && !account.disabled && !account.requires_sign_in)
                });
                self.accounts = accounts;
                let version = self.cached.lock().unwrap().version.clone();
                self.view("connected", version, None);
                Ok(())
            }
            Err(error) => {
                self.view(status_for_error(&error), None, Some(proxy_error_ref(&error)));
                Err(error)
            }
        }
    }

    /// Limits for one account of the current proxy. A rejected token beats every observation
    /// made before it; other failures surface (the cache keeps the last value, marked stale)
    /// unless the proxy observed newer, recent limits itself.
    fn quota(
        &mut self,
        endpoint: Endpoint,
        account: &Account,
        provider: ProviderId,
    ) -> std::result::Result<ProviderLimits, LimitsError> {
        let key = account_key(account).to_owned();
        // The list may have been read again since discovery: use the current entry.
        let current =
            self.accounts.iter().find(|item| account_key(item) == key && item.provider == account.provider).cloned();
        let Some(account) = current.filter(|_| self.endpoint == Some(endpoint)) else {
            return Err(LimitsError::NotConnected);
        };
        if account.requires_sign_in {
            return Err(LimitsError::TokenExpired);
        }
        if account.disabled {
            return Err(LimitsError::BadResponse);
        }
        let now = (self.clock)();
        let observed = cliproxy::observed_quota(&account).filter(|quota| now - quota.fetched_at < QUOTA_INTERVAL_MS);
        let read = self.quotas.entry(key.clone()).or_default();
        if let Some((error, at)) = read.failure.clone()
            && now - at < retry_after(&error)
        {
            return fallback(observed, &error, at, read.live.as_ref())
                .map(|quota| limits(quota, provider))
                .ok_or_else(|| limit_error(error));
        }
        if let Some((live, at)) = read.live.clone()
            && now - at < QUOTA_INTERVAL_MS
        {
            let quota = observed.filter(|quota| quota.fetched_at > live.fetched_at).unwrap_or(live);
            return Ok(limits(quota, provider));
        }
        let result = self.client().and_then(|client| client.quota(&account));
        let now = (self.clock)();
        let read = self.quotas.entry(key).or_default();
        match result {
            Ok(quota) => {
                read.failure = None;
                if quota.source == QuotaSource::Live {
                    read.live = Some((quota.clone(), now));
                }
                Ok(limits(quota, provider))
            }
            // The management key's problem, not the account's; the connection status shows it.
            Err(
                error @ (CliProxyError::Unauthorized
                | CliProxyError::Locked(_)
                | CliProxyError::MissingKey
                | CliProxyError::InvalidKey),
            ) => Err(limit_error(error)),
            Err(error) => {
                if error == CliProxyError::AccountUnauthorized {
                    read.live = None;
                }
                read.failure = Some((error.clone(), now));
                fallback(observed, &error, now, read.live.as_ref())
                    .map(|quota| limits(quota, provider))
                    .ok_or_else(|| limit_error(error))
            }
        }
    }

    fn refresh(&mut self, address: Option<String>, config: Option<PathBuf>) -> Result<View> {
        if let Some(address) = address.filter(|value| !value.trim().is_empty()) {
            let endpoint = Endpoint::parse(&address).ok_or("Use a local address, such as 127.0.0.1:8317")?;
            cliproxy::probe(&endpoint, self.transport.as_ref()).map_err(proxy_error)?;
            self.select(endpoint)?;
        } else {
            let hint = config.as_deref().and_then(|path| ConfigHint::read(&[path]));
            if hint.as_ref().is_some_and(|hint| hint.tls_enabled) {
                return Err("Burn supports a local HTTP listener. This config enables TLS.".into());
            }
            let found = self
                .endpoint
                .filter(|endpoint| cliproxy::probe(endpoint, self.transport.as_ref()).is_ok())
                .or_else(|| cliproxy::discover(hint.as_ref(), self.transport.as_ref()));
            if let Some(endpoint) = found {
                self.select(endpoint)?;
            } else {
                return Ok(self.view("notRunning", None, None));
            }
        }
        Ok(self.status())
    }

    fn status(&mut self) -> View {
        self.accounts_checked = None;
        let result = self.client().and_then(|client| client.server_info());
        match result.and_then(|server| {
            self.update_accounts()?;
            Ok(server.version)
        }) {
            Ok(version) => {
                self.accounts_checked = Some(Instant::now());
                self.view("connected", version, None)
            }
            Err(error) => {
                let status = status_for_error(&error);
                self.view(status, None, Some(proxy_error(error)))
            }
        }
    }

    fn view(&mut self, status: &'static str, version: Option<String>, message: Option<String>) -> View {
        let managed = self.process.as_mut().is_some_and(|child| matches!(child.try_wait(), Ok(None)));
        if !managed {
            self.process = None;
        }
        let accounts: Vec<_> =
            if status == "connected" { self.accounts.iter().filter_map(account_view).collect() } else { Vec::new() };
        let other_accounts = if status == "connected" { self.accounts.len() - accounts.len() } else { 0 };
        let view = View {
            endpoint: self.endpoint.map(|endpoint| endpoint.base_url()),
            status,
            message,
            version,
            accounts,
            other_accounts,
            managed,
        };
        *self.cached.lock().unwrap() = view.clone();
        view
    }

    fn find(&self, key: &str) -> Result<Account> {
        self.accounts
            .iter()
            .find(|account| provider_id(&account.provider).is_some() && account_key(account) == key)
            .cloned()
            .ok_or_else(|| "This account is no longer available".into())
    }

    fn cancel_login(&mut self) -> Result<()> {
        if let Some((session, _)) = self.login.take() {
            self.login_active.store(false, Ordering::Relaxed);
            self.client()
                .and_then(|client| client.cancel_login(&session.state, &UserAction::confirmed("Cancel sign-in")))
                .map_err(proxy_error)?;
        }
        Ok(())
    }

    fn start(&mut self, executable: PathBuf, config: PathBuf, restarting: bool) -> Result<View> {
        if !restarting && self.process.as_mut().is_some_and(|child| matches!(child.try_wait(), Ok(None))) {
            return Err("Burn already started CLIProxyAPI".into());
        }
        if !executable.is_absolute()
            || !executable.is_file()
            || !executable.extension().is_some_and(|extension| extension.eq_ignore_ascii_case("exe"))
            || !config.is_absolute()
            || !config.is_file()
        {
            return Err("Enter the full paths to CLIProxyAPI's .exe and config file".into());
        }
        let endpoint = service_endpoint(&config)?;
        verify_executable(&executable)?;
        if service_endpoint(&config)? != endpoint {
            return Err("The CLIProxyAPI listener settings changed. Check the config and try again.".into());
        }
        if restarting {
            self.stop()?;
        }
        let address: SocketAddr = endpoint.to_string().parse().expect("numeric loopback endpoint");
        match TcpStream::connect_timeout(&address, Duration::from_millis(250)) {
            Ok(_) => {
                return Err(format!(
                    "Port {} is already in use. Connect to the running proxy or choose a free port.",
                    endpoint.port
                ));
            }
            Err(error) if error.kind() == ErrorKind::ConnectionRefused => {}
            Err(_) => return Err("Could not check the CLIProxyAPI listener port".into()),
        }
        let mut child = proxy_command(&executable)
            .arg("-config")
            .arg(&config)
            .current_dir(config.parent().unwrap())
            .spawn()
            .map_err(|_| "Could not start CLIProxyAPI")?;
        // Ready means the public routes answer on the configured port. No saved endpoint is
        // needed, and a process that exits early (bad config, port taken) fails right away.
        let readiness = self.readiness.clone();
        let ready = wait_until_ready(&mut child, Duration::from_secs(8), || {
            cliproxy::probe(&endpoint, readiness.as_ref()).is_ok()
        });
        if let Err(message) = ready.and_then(|()| self.select(endpoint)) {
            let _ = child.kill();
            let _ = child.wait();
            return Ok(self.view("error", None, Some(message)));
        }
        self.process = Some(child);
        self.service = Some((executable, config));
        Ok(self.status())
    }

    fn stop(&mut self) -> Result<()> {
        if let Some(child) = self.process.as_mut()
            && child.try_wait().map_err(|_| "Could not check CLIProxyAPI")?.is_none()
        {
            child.kill().map_err(|_| "Could not stop CLIProxyAPI")?;
            child.wait().map_err(|_| "Could not stop CLIProxyAPI")?;
        }
        self.process = None;
        Ok(())
    }

    fn request(&mut self, request: Request) -> Result<serde_json::Value> {
        use serde_json::json;
        let action = UserAction::confirmed("CLIProxyAPI settings");
        Ok(match request {
            Request::Refresh { address, config } => json!(self.refresh(address, config)?),
            Request::StoreKey { key } => {
                let endpoint = self.endpoint.ok_or("Find CLIProxyAPI before adding a key")?;
                cliproxy::probe(&endpoint, self.transport.as_ref()).map_err(proxy_error)?;
                self.client().and_then(|client| client.store_management_key(&key, &action)).map_err(proxy_error)?;
                self.quotas.clear();
                json!(self.status())
            }
            Request::ForgetKey => {
                self.cancel_login()?;
                self.client().and_then(|client| client.remove_management_key(&action)).map_err(proxy_error)?;
                self.accounts.clear();
                self.accounts_checked = None;
                self.quotas.clear();
                json!(self.view("needsKey", None, None))
            }
            Request::Models { key } => {
                let account = self.find(&key)?;
                let models = self.client().and_then(|client| client.models(&account)).map_err(proxy_error)?;
                json!(models.into_iter().map(|model| model.display_name.unwrap_or(model.id)).collect::<Vec<_>>())
            }
            Request::Account { key, change } => {
                let account = self.find(&key)?;
                let client = self.client().map_err(proxy_error)?;
                match change {
                    AccountChange::Enable => client.set_disabled(false, &account, &action),
                    AccountChange::Disable => client.set_disabled(true, &account, &action),
                    AccountChange::Delete => client.delete(&account, &action),
                    AccountChange::ResetCooldown => client.reset_cooldown(&account, &action),
                    AccountChange::ReleaseSessions => client.release_affinity_of(&account, &action).map(drop),
                    AccountChange::Priority { priority, weight } => {
                        client.set_routing(priority, weight, &account, &action)
                    }
                }
                .map_err(proxy_error)?;
                self.quotas.remove(&key);
                json!(self.status())
            }
            Request::Routing => json!(routing_view(self.client().and_then(Client::routing).map_err(proxy_error)?)),
            Request::ChangeRouting { change, etag } => {
                let client = self.client().map_err(proxy_error)?;
                let tag = etag.as_deref();
                match change {
                    RoutingChange::Strategy(value) => {
                        let strategy = RoutingStrategy::normalize(&value).ok_or("Choose a routing strategy")?;
                        client.set_strategy(strategy, tag, &action)
                    }
                    RoutingChange::Affinity(value) => client.set_session_affinity(value, tag, &action),
                    RoutingChange::Ttl(value) => client.set_session_affinity_ttl(&value, tag, &action),
                }
                .map_err(proxy_error)?;
                json!(routing_view(client.routing().map_err(proxy_error)?))
            }
            Request::StartLogin { provider, key } => {
                if self.login.is_some() {
                    return Err("Cancel the current sign-in first".into());
                }
                let provider = Provider::parse(&provider);
                if provider_id(&provider).is_none() {
                    return Err("Choose a supported provider".into());
                }
                let account = key.as_deref().map(|key| self.find(key)).transpose()?;
                if account.as_ref().is_some_and(|account| account.provider != provider) {
                    return Err("The account belongs to a different provider".into());
                }
                let client = self.client().map_err(proxy_error)?;
                let session = client.start_login(&provider, account.as_ref(), &action).map_err(proxy_error)?;
                if let Err(error) = open_browser(&session.url) {
                    let _ = client.cancel_login(&session.state, &action);
                    return Err(error);
                }
                self.login = Some((session, Instant::now()));
                self.login_active.store(true, Ordering::Relaxed);
                json!("waiting")
            }
            Request::PollLogin => {
                let (session, started) = self.login.clone().ok_or("Sign-in has ended")?;
                if started.elapsed() >= Duration::from_secs(300) {
                    let _ = self.cancel_login();
                    return Err("Sign-in timed out. Try again.".into());
                }
                match self.client().and_then(|client| client.login_status(&session.state)) {
                    Ok(LoginStatus::Waiting) => json!("waiting"),
                    Ok(LoginStatus::Completed { .. }) => {
                        self.login = None;
                        self.login_active.store(false, Ordering::Relaxed);
                        json!("done")
                    }
                    Ok(LoginStatus::Failed(_)) => {
                        self.login = None;
                        self.login_active.store(false, Ordering::Relaxed);
                        return Err("Sign-in failed. Try again.".into());
                    }
                    Err(error) => {
                        let _ = self.cancel_login();
                        return Err(proxy_error(error));
                    }
                }
            }
            Request::CancelLogin => {
                self.cancel_login()?;
                serde_json::Value::Null
            }
            Request::Start { executable, config } => json!(self.start(executable, config, false)?),
            Request::Stop => {
                self.stop()?;
                json!(self.view("notRunning", None, None))
            }
            Request::Restart => {
                let (executable, config) = self.service.clone().ok_or("Burn did not start CLIProxyAPI")?;
                json!(self.start(executable, config, true)?)
            }
        })
    }
}

fn service_endpoint(config: &Path) -> Result<Endpoint> {
    let env = config.with_file_name(".env");
    if !matches!(env.symlink_metadata(), Err(error) if error.kind() == ErrorKind::NotFound) {
        return Err("CLIProxyAPI can load another config through a .env file. Use a config directory without .env for Burn-managed startup.".into());
    }
    cliproxy::read_listener(config).ok_or_else(|| {
        "Set server.host to \"127.0.0.1\" and server.port to a valid port in the selected config. Use a single YAML document with TLS off.".into()
    })
}

fn proxy_command(executable: &Path) -> Command {
    let mut command = Command::new(executable);
    // These variables can make v8 read a remote config instead of the selected local file.
    for key in ["HOME_JWT", "PGSTORE_DSN", "GITSTORE_GIT_URL", "OBJECTSTORE_ENDPOINT", "DEPLOY"] {
        command.env_remove(key).env_remove(key.to_ascii_lowercase());
    }
    command.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    command
}

fn verify_executable(executable: &Path) -> Result<()> {
    let error = || "Choose a CLIProxyAPI v8 executable so Burn can verify how the config is read.".to_owned();
    // Help prints the version before exiting. Point plugin bootstrap at the null device.
    let mut child = proxy_command(executable)
        .args(["-config", if cfg!(windows) { "NUL" } else { "/dev/null" }, "-h"])
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|_| error())?;
    let mut version_ok = false;
    let checked = wait_for_service(Duration::from_secs(3), || match child.try_wait() {
        Ok(None) => Ok(false),
        Ok(Some(status)) if status.success() => {
            let mut output = String::new();
            child.stdout.take().unwrap().take(4096).read_to_string(&mut output).map_err(|_| error())?;
            version_ok = output.lines().any(|line| {
                let Some(version) = line.strip_prefix("CLIProxyAPI Version: ").and_then(|line| line.split(',').next())
                else {
                    return false;
                };
                let parts: Vec<_> = version.trim_start_matches('v').split('.').collect();
                parts.len() == 3 && parts[0] == "8" && parts[1..].iter().all(|part| part.parse::<u32>().is_ok())
            });
            Ok(true)
        }
        _ => Err(error()),
    });
    if checked.is_err() || !version_ok {
        let _ = child.kill();
        let _ = child.wait();
        return Err(error());
    }
    Ok(())
}

/// Waits for `ready`, checking before and after each probe that the process still runs.
fn wait_until_ready(child: &mut Child, timeout: Duration, mut ready: impl FnMut() -> bool) -> Result<()> {
    wait_for_service(timeout, || {
        check_running(child)?;
        let answered = ready();
        check_running(child)?;
        Ok(answered)
    })
}

fn check_running(child: &mut Child) -> Result<()> {
    match child.try_wait() {
        Ok(None) => Ok(()),
        Ok(Some(status)) => {
            Err(format!("CLIProxyAPI exited before it was ready ({status}). Check the selected config."))
        }
        Err(_) => Err("Could not check the CLIProxyAPI process".into()),
    }
}

fn wait_for_service(timeout: Duration, mut check: impl FnMut() -> Result<bool>) -> Result<()> {
    let deadline = Instant::now() + timeout;
    loop {
        if check()? {
            return Ok(());
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("CLIProxyAPI did not answer on the configured port in time. Check the config.".into());
        }
        std::thread::sleep(remaining.min(Duration::from_millis(150)));
    }
}

/// The proxy's own recent observation stands in for a failed read when it is newer than what
/// Burn knows: after a rejected token only if made later, otherwise if newer than the last value.
fn fallback(
    observed: Option<Quota>,
    error: &CliProxyError,
    failed_at: i64,
    live: Option<&(Quota, i64)>,
) -> Option<Quota> {
    let observed = observed?;
    let newer_than = if *error == CliProxyError::AccountUnauthorized {
        failed_at
    } else {
        live.map_or(i64::MIN, |(quota, _)| quota.fetched_at)
    };
    (observed.fetched_at > newer_than).then_some(observed)
}

fn retry_after(error: &CliProxyError) -> i64 {
    if *error == CliProxyError::AccountUnauthorized { QUOTA_INTERVAL_MS } else { RETRY_INTERVAL_MS }
}

fn limits(quota: Quota, provider: ProviderId) -> ProviderLimits {
    ProviderLimits { provider, plan: quota.plan, windows: quota.windows, fetched_at: quota.fetched_at }
}

/// Everything the connection talks to, so tests can script it.
struct Io {
    probe: Arc<dyn Transport>,
    readiness: Arc<dyn Transport>,
    management: Arc<dyn Transport>,
    secrets: Arc<dyn SecretStore>,
    clock: Clock,
}

#[tauri::command]
pub async fn cli_proxy(
    proxy: State<'_, Arc<Proxy>>,
    model: State<'_, Arc<Model>>,
    request: Request,
) -> Result<serde_json::Value> {
    let proxy = proxy.inner().clone();
    let model = model.inner().clone();
    let refresh = matches!(
        &request,
        Request::Refresh { .. }
            | Request::StoreKey { .. }
            | Request::ForgetKey
            | Request::Account { .. }
            | Request::Start { .. }
            | Request::Stop
            | Request::Restart
    );
    tauri::async_runtime::spawn_blocking(move || {
        let result = proxy.0.lock().unwrap().request(request);
        if refresh {
            model.changed();
            model.refresh_account_source(SOURCE);
        }
        result
    })
    .await
    .map_err(|_| "CLIProxyAPI operation failed".to_owned())?
}

fn provider_id(provider: &Provider) -> Option<ProviderId> {
    match provider {
        Provider::Claude => Some(ProviderId::Claude),
        Provider::Codex => Some(ProviderId::Codex),
        Provider::Antigravity => Some(ProviderId::Antigravity),
        Provider::Other(_) => None,
    }
}

fn account_key(account: &Account) -> &str {
    if account.auth_index.is_empty() { &account.name } else { &account.auth_index }
}

fn account_view(account: &Account) -> Option<AccountView> {
    let status = if account.requires_sign_in {
        "Sign-in required".into()
    } else if account.disabled {
        "Disabled".into()
    } else if account.quota_blocked {
        "Cooling down".into()
    } else if account.unavailable {
        "Unavailable".into()
    } else if account.status == "active" {
        "Active".into()
    } else {
        account.status.clone()
    };
    Some(AccountView {
        key: account_key(account).to_owned(),
        label: account.label.clone().or_else(|| account.email.clone()).unwrap_or_else(|| account.name.clone()),
        provider: provider_id(&account.provider)?,
        status,
        disabled: account.disabled,
        requires_sign_in: account.requires_sign_in,
        priority: account.priority,
        weight: account.weight,
    })
}

fn routing_view(routing: Routing) -> RoutingView {
    RoutingView {
        strategy: routing.strategy.map(RoutingStrategy::as_str),
        affinity: routing.session_affinity,
        ttl: routing.session_affinity_ttl,
        etag: routing.etag,
    }
}

fn status_for_error(error: &CliProxyError) -> &'static str {
    match error {
        CliProxyError::MissingKey => "needsKey",
        CliProxyError::Unauthorized => "keyRejected",
        CliProxyError::Locked(_) => "locked",
        CliProxyError::ManagementKeyNotSet | CliProxyError::ManagementUnavailable => "managementOff",
        CliProxyError::NotRunning => "notRunning",
        _ => "error",
    }
}

fn proxy_error(error: CliProxyError) -> String {
    proxy_error_ref(&error)
}

fn proxy_error_ref(error: &CliProxyError) -> String {
    match error {
        CliProxyError::Locked(_) => "CLIProxyAPI temporarily locked management access. Wait for the lock to expire before entering a different key.".into(),
        CliProxyError::Forbidden(_) => "CLIProxyAPI refused the request".into(),
        CliProxyError::NotFound(_) => "CLIProxyAPI could not find this item".into(),
        CliProxyError::Http(code, _) => format!("CLIProxyAPI request failed ({code})"),
        _ => error.to_string(),
    }
}

fn limit_error(error: CliProxyError) -> LimitsError {
    match error {
        CliProxyError::AccountUnauthorized => LimitsError::TokenExpired,
        CliProxyError::MissingKey => LimitsError::NotConnected,
        CliProxyError::NotRunning | CliProxyError::TimedOut | CliProxyError::Transport(_) => {
            LimitsError::Network("CLIProxyAPI".into())
        }
        _ => LimitsError::BadResponse,
    }
}

#[cfg(windows)]
fn open_browser(url: &str) -> Result<()> {
    use windows::Win32::UI::{Shell::ShellExecuteW, WindowsAndMessaging::SW_SHOWNORMAL};
    use windows::core::{HSTRING, PCWSTR, w};
    let url = HSTRING::from(url);
    let result =
        unsafe { ShellExecuteW(None, w!("open"), PCWSTR(url.as_ptr()), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL) };
    if result.0 as isize <= 32 {
        return Err("Could not open the sign-in page".into());
    }
    Ok(())
}

#[cfg(not(windows))]
fn open_browser(_url: &str) -> Result<()> {
    Err("CLIProxyAPI browser sign-in is available on Windows".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn account(value: serde_json::Value) -> Account {
        Account::from_json(&value).unwrap()
    }

    #[test]
    fn requests_match_the_panel_contract() {
        let request: Request = serde_json::from_value(json!({
            "kind": "account", "key": "3", "change": { "kind": "priority", "priority": 2 }
        }))
        .unwrap();
        assert!(matches!(
            request,
            Request::Account { change: AccountChange::Priority { priority: Some(2), weight: None }, .. }
        ));
        let request: Request = serde_json::from_value(json!({
            "kind": "changeRouting", "change": { "kind": "strategy", "value": "fill-first" }, "etag": null
        }))
        .unwrap();
        assert!(matches!(request, Request::ChangeRouting { change: RoutingChange::Strategy(_), etag: None }));
        let request: Request = serde_json::from_value(json!({ "kind": "startLogin", "provider": "codex" })).unwrap();
        assert!(matches!(request, Request::StartLogin { key: None, .. }));
    }

    #[test]
    fn only_card_providers_reach_the_panel() {
        let codex =
            account(json!({ "name": "c.json", "auth_index": "7", "provider": "codex", "email": "a@example.com",
            "status": "active", "quota_blocked": true }));
        let view = account_view(&codex).unwrap();
        assert_eq!(
            (view.key.as_str(), view.label.as_str(), view.status.as_str()),
            ("7", "a@example.com", "Cooling down")
        );
        let gemini = account(json!({ "name": "g.json", "auth_index": "8", "provider": "gemini" }));
        assert!(account_view(&gemini).is_none());
        let unindexed = account(json!({ "name": "c2.json", "provider": "claude", "requires_sign_in": true }));
        assert_eq!(account_key(&unindexed), "c2.json");
        assert_eq!(account_view(&unindexed).unwrap().status, "Sign-in required");
    }

    #[test]
    fn proxy_errors_keep_cached_limits_meaningful() {
        assert!(matches!(limit_error(CliProxyError::AccountUnauthorized), LimitsError::TokenExpired));
        assert!(matches!(limit_error(CliProxyError::MissingKey), LimitsError::NotConnected));
        assert!(matches!(limit_error(CliProxyError::NotRunning), LimitsError::Network(_)));
        assert!(matches!(limit_error(CliProxyError::Unauthorized), LimitsError::BadResponse));
    }

    #[test]
    fn no_saved_proxy_means_no_accounts_and_no_requests() {
        let root = std::env::temp_dir().join(format!("burn-proxy-{}", std::process::id()));
        let proxy = Proxy::new(&Paths::with_home(&root, root.join("data")));
        let source = proxy.source();
        assert_eq!(source.id, SOURCE);
        assert!((source.discover)().unwrap().is_empty());
        let cached = proxy.cached_view();
        assert_eq!(cached.status, "notRunning");
        assert!(cached.endpoint.is_none());
        assert!(cached.accounts.is_empty());
    }

    #[test]
    fn cached_view_surfaces_in_model_snapshot_without_network_io() {
        let root = std::env::temp_dir().join(format!("burn-proxy-snap-{}", std::process::id()));
        let paths = Paths::with_home(&root, root.join("data"));
        let proxy = Proxy::new(&paths);
        let model = Model::with_account_sources(paths, vec![proxy.source()]);
        let reader_proxy = proxy.clone();
        model.set_proxy_reader(Box::new(move || reader_proxy.cached_view()));

        // IPC can hold the connection lock while waiting for the server.
        let request_in_flight = proxy.0.lock().unwrap();
        let (send, receive) = std::sync::mpsc::channel();
        let read = std::thread::spawn(move || send.send(model.snapshot()).unwrap());
        let result = receive.recv_timeout(Duration::from_secs(2));
        drop(request_in_flight);
        read.join().unwrap();
        let snap = result.expect("reading the snapshot should not wait for proxy requests");
        let value = serde_json::to_value(&snap).unwrap();
        assert_eq!(value["proxy"]["status"], "notRunning");
        assert_eq!(value["proxy"]["otherAccounts"], 0);
        assert_eq!(value["proxy"]["accounts"], json!([]));
    }

    // ---- Scripted proxies -----------------------------------------------------------------

    use burn_core::accounts::{AccountCache, AccountSnapshot, LimitState};
    use burn_core::cliproxy::MemorySecretStore;
    use std::collections::HashSet;
    use std::sync::atomic::{AtomicI64, Ordering};

    #[derive(Default)]
    struct Script {
        up: HashSet<u16>,
        files: HashMap<u16, Vec<serde_json::Value>>,
        /// Upstream answer per `auth_index`: (status_code, body).
        usage: HashMap<String, (u16, String)>,
        /// The Codex workspace each account must be read with.
        workspace: HashMap<String, String>,
        /// (method, port, path, JSON body) of every request that reached a proxy.
        sent: Vec<(String, u16, String, serde_json::Value)>,
        /// Paths of requests that found nothing listening.
        refused: Vec<String>,
    }

    #[derive(Clone, Default)]
    struct Fake(Arc<Mutex<Script>>);

    impl Fake {
        fn with<T>(&self, body: impl FnOnce(&mut Script) -> T) -> T {
            body(&mut self.0.lock().unwrap())
        }

        fn count(&self, method: &str, path: &str) -> usize {
            self.with(|s| s.sent.iter().filter(|(m, _, p, _)| m == method && p == path).count())
        }

        fn api_calls(&self, index: &str) -> usize {
            self.with(|s| {
                s.sent
                    .iter()
                    .filter(|(_, _, p, body)| p == "/v8/management/requests/api-call" && body["auth_index"] == index)
                    .count()
            })
        }
    }

    impl Transport for Fake {
        fn send(&self, request: &cliproxy::Request) -> std::result::Result<cliproxy::Response, CliProxyError> {
            // Scripted proxies listen on IPv4 only; discovery also tries [::1].
            let (v4, rest) = match request.url.strip_prefix("http://127.0.0.1:") {
                Some(rest) => (true, rest),
                None => (false, request.url.strip_prefix("http://[::1]:").expect("loopback")),
            };
            let (port, path) =
                rest.split_once('/').map(|(port, path)| (port.parse::<u16>().unwrap(), format!("/{path}"))).unwrap();
            let path = path.split('?').next().unwrap().to_owned();
            let body: serde_json::Value =
                request.body.as_deref().and_then(|body| serde_json::from_slice(body).ok()).unwrap_or_default();
            let mut script = self.0.lock().unwrap();
            if !v4 || !script.up.contains(&port) {
                script.refused.push(path);
                return Err(CliProxyError::NotRunning);
            }
            script.sent.push((request.method.to_owned(), port, path.clone(), body.clone()));
            let reply = |status: u16, value: serde_json::Value| cliproxy::Response {
                status,
                headers: [("x-cpa-version".to_owned(), "8.1.28".to_owned())].into(),
                body: serde_json::to_vec(&value).unwrap(),
            };
            Ok(match (request.method, path.as_str()) {
                ("GET", "/healthz") => reply(200, json!({ "status": "ok" })),
                ("GET", "/") => reply(200, json!({ "message": "CLI Proxy API Server" })),
                ("GET", "/v8/management/server/server-id") => reply(200, json!({ "server-id": format!("srv-{port}") })),
                ("GET", "/v8/management/config/routing") => reply(200, json!({ "strategy": "round-robin" })),
                ("PUT", "/v8/management/config/routing/strategy") => reply(200, json!({ "status": "ok" })),
                ("GET", "/v8/management/credentials") => {
                    reply(200, json!({ "files": script.files.get(&port).cloned().unwrap_or_default() }))
                }
                ("POST", "/v8/management/routing/cooldown/reset") => reply(200, json!({ "status": "ok" })),
                ("POST", "/v8/management/requests/api-call") => {
                    let index = body["auth_index"].as_str().unwrap_or_default();
                    let sent = body["header"]["ChatGPT-Account-Id"].as_str();
                    // A read sent with another account's workspace would mix their limits.
                    match script.usage.get(index) {
                        Some((code, text)) if sent == script.workspace.get(index).map(String::as_str) => {
                            reply(200, json!({ "status_code": code, "body": text }))
                        }
                        _ => reply(200, json!({ "status_code": 500, "body": "{}" })),
                    }
                }
                _ => reply(404, json!({ "error": "not found" })),
            })
        }
    }

    struct Rig {
        fake: Fake,
        clock: Arc<AtomicI64>,
        proxy: Arc<Proxy>,
        cache: AccountCache,
        root: PathBuf,
    }

    impl Drop for Rig {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }

    const T0: i64 = 1_797_501_600_000;

    fn codex(index: &str, email: &str, workspace: &str, observed: Option<(i64, u32)>) -> serde_json::Value {
        let mut file = json!({
            "id": format!("codex-{email}-team.json"), "auth_index": index, "name": format!("codex-{email}-team.json"),
            "provider": "codex", "label": email, "email": email, "status": "active", "disabled": false,
            "id_token": { "chatgpt_account_id": workspace, "plan_type": "team" },
        });
        if let Some((at, percent)) = observed {
            file["quota"] = json!({
                "observed_at": chrono::DateTime::from_timestamp_millis(at).unwrap().to_rfc3339(),
                "signals": {
                    "X-Codex-Primary-Used-Percent": percent.to_string(), "X-Codex-Primary-Window-Minutes": "300",
                    "X-Codex-Secondary-Used-Percent": percent.to_string(), "X-Codex-Secondary-Window-Minutes": "10080",
                },
            });
        }
        file
    }

    fn usage(five: u32, five_reset: i64, week: u32, week_reset: i64) -> (u16, String) {
        let body = json!({ "plan_type": "team", "rate_limit": {
            "primary_window": { "used_percent": five, "limit_window_seconds": 18000, "reset_at": five_reset },
            "secondary_window": { "used_percent": week, "limit_window_seconds": 604800, "reset_at": week_reset },
        }});
        (200, body.to_string())
    }

    fn rig(name: &str) -> Rig {
        let fake = Fake::default();
        let t0 = T0 / 1000;
        fake.with(|s| {
            s.up.insert(8317);
            s.files.insert(
                8317,
                vec![
                    codex("c0dea1", "alpha@example.com", "ws-alpha", None),
                    codex("c0deb2", "beta@example.com", "ws-beta", None),
                ],
            );
            s.workspace =
                [("c0dea1".to_owned(), "ws-alpha".to_owned()), ("c0deb2".to_owned(), "ws-beta".to_owned())].into();
            s.usage.insert("c0dea1".into(), usage(20, t0 + 3600, 40, t0 + 3 * 86400));
            s.usage.insert("c0deb2".into(), usage(70, t0 + 7200, 10, t0 + 6 * 86400));
        });
        let root = std::env::temp_dir().join(format!("burn-proxy-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let clock = Arc::new(AtomicI64::new(T0));
        let secrets = MemorySecretStore::with_key("k", Endpoint::default());
        secrets.set_management_key("k2", &Endpoint::new(cliproxy::Host::V4, 9001).unwrap()).unwrap();
        let time = clock.clone();
        let proxy = Proxy::with_io(
            &Paths::with_home(&root, root.join("data")),
            Io {
                probe: Arc::new(fake.clone()),
                readiness: Arc::new(fake.clone()),
                management: Arc::new(fake.clone()),
                secrets: Arc::new(secrets),
                clock: Arc::new(move || time.load(Ordering::SeqCst)),
            },
        );
        Rig { fake, clock, proxy, cache: AccountCache::default(), root }
    }

    impl Rig {
        fn request(&self, request: Request) -> Result<serde_json::Value> {
            self.proxy.0.lock().unwrap().request(request)
        }

        fn connect(&self, address: &str) -> serde_json::Value {
            self.request(Request::Refresh { address: Some(address.into()), config: None }).unwrap()
        }

        /// One account-cache refresh of the proxy source, reads included, as the model runs it.
        fn refresh(&mut self) {
            assert!(self.cache.begin_discovery(SOURCE, Duration::ZERO));
            let (_, reads) = self.cache.finish_discovery(SOURCE, (self.proxy.source().discover)());
            for read in reads {
                self.cache.finish_read(read.run());
            }
        }

        fn advance(&self, seconds: i64) {
            self.clock.fetch_add(seconds * 1000, Ordering::SeqCst);
        }

        fn snapshot(&self, label: &str) -> Option<&AccountSnapshot> {
            self.cache.snapshots().values().find(|snapshot| snapshot.account.label.as_deref() == Some(label))
        }

        fn windows(&self, label: &str) -> Vec<(String, f64)> {
            self.snapshot(label)
                .and_then(|snapshot| snapshot.state.limits())
                .map(|limits| limits.windows.iter().map(|w| (w.id.clone(), w.percent)).collect())
                .unwrap_or_default()
        }

        fn state(&self, label: &str) -> &'static str {
            match self.snapshot(label).map(|snapshot| &snapshot.state) {
                Some(LimitState::Loaded { .. }) => "loaded",
                Some(LimitState::SignedOut) => "signedOut",
                Some(LimitState::Failed { last: Some(_), .. }) => "stale",
                Some(LimitState::Failed { last: None, .. }) => "failed",
                Some(LimitState::Loading) => "loading",
                None => "missing",
            }
        }
    }

    fn pairs(values: &[(&str, f64)]) -> Vec<(String, f64)> {
        values.iter().map(|(id, percent)| (id.to_string(), *percent)).collect()
    }

    #[test]
    fn two_codex_workspaces_keep_independent_windows_when_one_loses_authorization() {
        let mut rig = rig("two-codex");
        assert_eq!(rig.connect("127.0.0.1:8317")["status"], "connected");
        rig.refresh();
        assert_eq!(rig.windows("alpha@example.com"), pairs(&[("5h", 20.0), ("week", 40.0)]));
        assert_eq!(rig.windows("beta@example.com"), pairs(&[("5h", 70.0), ("week", 10.0)]));
        let resets = |label: &str| -> Vec<Option<i64>> {
            rig.snapshot(label).unwrap().state.limits().unwrap().windows.iter().map(|w| w.resets_at).collect()
        };
        assert_eq!(resets("alpha@example.com"), vec![Some(T0 + 3_600_000), Some(T0 + 3 * 86_400_000)]);
        assert_eq!(resets("beta@example.com"), vec![Some(T0 + 7_200_000), Some(T0 + 6 * 86_400_000)]);
        assert_eq!((rig.fake.api_calls("c0dea1"), rig.fake.api_calls("c0deb2")), (1, 1));

        // Alpha loses authorization; the proxy still lists a recent observation made before.
        rig.fake.with(|s| {
            s.usage.insert("c0dea1".into(), (401, "{\"error\":\"token revoked\"}".into()));
            s.files.get_mut(&8317).unwrap()[0] =
                codex("c0dea1", "alpha@example.com", "ws-alpha", Some((T0 + 500_000, 5)));
        });
        rig.advance(601);
        rig.refresh();
        assert_eq!(rig.state("alpha@example.com"), "signedOut");
        assert_eq!(rig.windows("beta@example.com"), pairs(&[("5h", 70.0), ("week", 10.0)]));
        assert_eq!((rig.fake.api_calls("c0dea1"), rig.fake.api_calls("c0deb2")), (2, 2));

        // No retry storm and no stale success: the rejection stands, Beta stays cached.
        for _ in 0..4 {
            rig.advance(120);
            rig.refresh();
            assert_eq!(rig.state("alpha@example.com"), "signedOut");
            assert_eq!(rig.windows("beta@example.com"), pairs(&[("5h", 70.0), ("week", 10.0)]));
        }
        assert_eq!((rig.fake.api_calls("c0dea1"), rig.fake.api_calls("c0deb2")), (2, 2));

        // Once the proxy observes Alpha working after the rejection, that newer value shows.
        let now = rig.clock.load(Ordering::SeqCst);
        rig.fake.with(|s| {
            s.files.get_mut(&8317).unwrap()[0] = codex("c0dea1", "alpha@example.com", "ws-alpha", Some((now, 7)))
        });
        rig.refresh();
        assert_eq!(rig.windows("alpha@example.com"), pairs(&[("5h", 7.0), ("week", 7.0)]));
        assert_eq!(rig.fake.api_calls("c0dea1"), 2);
    }

    #[test]
    fn transient_failure_keeps_last_limits_visibly_stale_and_retries_on_time() {
        let mut rig = rig("transient");
        rig.connect("127.0.0.1:8317");
        rig.refresh();
        assert_eq!(rig.state("alpha@example.com"), "loaded");

        // An old observation must not pass for a current value.
        rig.fake.with(|s| {
            s.usage.insert("c0dea1".into(), (503, "{}".into()));
            s.files.get_mut(&8317).unwrap()[0] =
                codex("c0dea1", "alpha@example.com", "ws-alpha", Some((T0 - 3_000_000, 1)));
        });
        rig.advance(601);
        rig.refresh();
        assert_eq!(rig.state("alpha@example.com"), "stale");
        assert_eq!(rig.windows("alpha@example.com"), pairs(&[("5h", 20.0), ("week", 40.0)]));
        assert_eq!(rig.fake.api_calls("c0dea1"), 2);

        rig.advance(30);
        rig.refresh();
        assert_eq!(rig.state("alpha@example.com"), "stale");
        assert_eq!(rig.fake.api_calls("c0dea1"), 2);

        rig.fake.with(|s| s.usage.insert("c0dea1".into(), usage(25, 1, 41, 2)));
        rig.advance(31);
        rig.refresh();
        assert_eq!(rig.fake.api_calls("c0dea1"), 3);
        assert_eq!(rig.state("alpha@example.com"), "loaded");
        assert_eq!(rig.windows("alpha@example.com"), pairs(&[("5h", 25.0), ("week", 41.0)]));
    }

    #[test]
    fn outage_and_rediscovery_keep_configured_accounts_until_recovery() {
        let mut rig = rig("outage");
        // Alpha's token is already rejected: it must not get old limits back during the outage.
        rig.fake.with(|s| s.usage.insert("c0dea1".into(), (401, "{}".into())));
        rig.connect("127.0.0.1:8317");
        rig.refresh();
        assert_eq!((rig.state("alpha@example.com"), rig.state("beta@example.com")), ("signedOut", "loaded"));

        rig.fake.with(|s| s.up.clear());
        rig.refresh();
        assert_eq!(rig.proxy.cached_view().status, "notRunning");
        // Rediscovery from Settings does not find it; the panel keeps refreshing.
        assert_eq!(rig.request(Request::Refresh { address: None, config: None }).unwrap()["status"], "notRunning");
        let management_attempts =
            |rig: &Rig| rig.fake.with(|s| s.refused.iter().filter(|p| p.starts_with("/v8/")).count());
        let before = management_attempts(&rig);
        for _ in 0..3 {
            rig.advance(120);
            rig.refresh();
            assert_eq!(rig.cache.snapshots().len(), 2);
            assert_eq!(rig.state("beta@example.com"), "stale");
            assert_eq!(rig.windows("beta@example.com"), pairs(&[("5h", 70.0), ("week", 10.0)]));
            assert!(rig.snapshot("alpha@example.com").unwrap().state.limits().is_none());
        }
        // Rechecks probe the public routes first: the key never went to the dead port.
        assert_eq!(management_attempts(&rig), before);

        rig.fake.with(|s| {
            s.up.insert(8317);
            s.usage.insert("c0deb2".into(), usage(72, 1, 11, 2));
        });
        rig.advance(600);
        rig.refresh();
        assert_eq!(rig.proxy.cached_view().status, "connected");
        assert_eq!(rig.state("beta@example.com"), "loaded");
        assert_eq!(rig.windows("beta@example.com"), pairs(&[("5h", 72.0), ("week", 11.0)]));
        assert_eq!(rig.state("alpha@example.com"), "signedOut");
    }

    #[test]
    fn forgetting_the_key_or_switching_proxy_drops_accounts() {
        let mut rig = rig("switch");
        rig.fake.with(|s| {
            s.up.insert(9001);
            s.files.insert(9001, vec![codex("0ther9", "gamma@example.com", "ws-g", None)]);
        });
        rig.connect("127.0.0.1:8317");
        rig.refresh();
        assert_eq!(rig.cache.snapshots().len(), 2);
        rig.connect("127.0.0.1:9001");
        rig.refresh();
        let labels: Vec<_> = rig.cache.snapshots().values().filter_map(|s| s.account.label.clone()).collect();
        assert_eq!(labels, vec!["gamma@example.com".to_owned()]);
        rig.request(Request::ForgetKey).unwrap();
        rig.refresh();
        assert!(rig.cache.snapshots().is_empty());
    }

    #[test]
    fn settings_and_the_account_source_share_one_credentials_read() {
        let mut rig = rig("budget");
        rig.connect("127.0.0.1:8317");
        rig.refresh();
        assert_eq!(rig.fake.count("GET", "/v8/management/server/server-id"), 1);
        assert_eq!(rig.fake.count("GET", "/v8/management/credentials"), 1);
        assert_eq!(rig.fake.count("POST", "/v8/management/requests/api-call"), 2);

        // An account change re-reads the list once; the cache refresh right after reuses it and
        // reads only the changed account's limits again.
        rig.request(Request::Account { key: "c0deb2".into(), change: AccountChange::ResetCooldown }).unwrap();
        rig.refresh();
        assert_eq!(rig.fake.count("GET", "/v8/management/credentials"), 2);
        assert_eq!((rig.fake.api_calls("c0dea1"), rig.fake.api_calls("c0deb2")), (1, 2));

        // A routing write reads the routing back once and returns it.
        let routing = rig
            .request(Request::ChangeRouting { change: RoutingChange::Strategy("fill-first".into()), etag: None })
            .unwrap();
        assert_eq!(routing["strategy"], "round-robin");
        assert_eq!(rig.fake.count("GET", "/v8/management/config/routing"), 1);

        // A later refresh with nothing new from Settings lists again but asks no provider.
        rig.advance(120);
        rig.refresh();
        assert_eq!(rig.fake.count("GET", "/v8/management/credentials"), 3);
        assert_eq!(rig.fake.count("POST", "/v8/management/requests/api-call"), 3);
    }

    // ---- Burn-managed start ---------------------------------------------------------------

    #[cfg(unix)]
    fn fake_executable(dir: &Path, started: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let path = dir.join("cliproxyapi.exe");
        let script = format!(
            "#!/bin/sh\nif [ \"$3\" = \"-h\" ]; then echo \"CLIProxyAPI Version: 8.1.28, Commit: test, BuiltAt: now\"; exit 0; fi\n{started}\n"
        );
        std::fs::write(&path, script).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    #[cfg(unix)]
    fn free_port() -> u16 {
        std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
    }

    #[cfg(unix)]
    #[test]
    fn start_fails_fast_when_the_process_exits_and_saves_nothing() {
        let rig = rig("start-exit");
        let dir = rig.root.join("cpa");
        std::fs::create_dir_all(&dir).unwrap();
        let port = free_port();
        let config = dir.join("config.yaml");
        std::fs::write(&config, format!("server:\n  host: \"127.0.0.1\"\n  port: {port}\n")).unwrap();
        let executable = fake_executable(&dir, "exit 3");
        let started = Instant::now();
        let view = rig.request(Request::Start { executable, config }).unwrap();
        assert!(started.elapsed() < Duration::from_secs(4));
        assert_eq!(view["status"], "error");
        assert!(view["message"].as_str().unwrap().contains("exited before it was ready"));
        assert!(view["endpoint"].is_null());
        assert!(!rig.root.join("data").join("cliproxy-endpoint").exists());
    }

    #[cfg(unix)]
    #[test]
    fn start_completes_through_the_public_probe_on_the_configured_port() {
        let rig = rig("start-ready");
        let dir = rig.root.join("cpa");
        std::fs::create_dir_all(&dir).unwrap();
        let port = free_port();
        let config = dir.join("config.yaml");
        std::fs::write(&config, format!("server:\n  host: \"127.0.0.1\"\n  port: {port}\n")).unwrap();
        let executable = fake_executable(&dir, "exec sleep 30");
        let endpoint = Endpoint::new(cliproxy::Host::V4, port).unwrap();
        rig.proxy.0.lock().unwrap().secrets.set_management_key("k", &endpoint).unwrap();
        rig.fake.with(|s| {
            s.up.insert(port);
        });
        let view = rig.request(Request::Start { executable, config: config.clone() }).unwrap();
        assert_eq!(view["status"], "connected");
        assert_eq!(view["endpoint"], endpoint.base_url());
        assert_eq!(view["managed"], true);
        assert_eq!(
            rig.fake.with(|s| s.sent.iter().filter(|(_, p, path, _)| *p == port && path == "/healthz").count()),
            1
        );
        rig.request(Request::Stop).unwrap();

        // An unsafe listener is refused before anything runs, and the file stays as it was.
        let unsafe_config = "server:\n  host: \"\"\n  port: 8317\n";
        std::fs::write(&config, unsafe_config).unwrap();
        let refused = rig.request(Request::Start { executable: dir.join("cliproxyapi.exe"), config: config.clone() });
        assert!(refused.unwrap_err().contains("server.host"));
        assert_eq!(std::fs::read_to_string(&config).unwrap(), unsafe_config);
    }

    #[cfg(unix)]
    #[test]
    fn readiness_is_bounded() {
        let mut child = Command::new("/bin/sh").args(["-c", "exec sleep 5"]).spawn().unwrap();
        let started = Instant::now();
        let error = wait_until_ready(&mut child, Duration::from_millis(300), || false).unwrap_err();
        assert!(error.contains("did not answer"));
        assert!(started.elapsed() < Duration::from_secs(2));
        let _ = child.kill();
        let _ = child.wait();
    }
}
