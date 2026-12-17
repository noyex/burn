//! CLIProxyAPI settings and the shared account source. All operations run off the UI thread.

use crate::model::Model;
use burn_core::accounts::{AccountSource, DiscoveredAccount};
#[cfg(windows)]
use burn_core::cliproxy::CredentialManagerStore as Secrets;
#[cfg(not(windows))]
use burn_core::cliproxy::MemorySecretStore as Secrets;
use burn_core::cliproxy::{
    self, Account, CliProxyError, Client, ConfigHint, Endpoint, LoginSession, LoginStatus, Provider, Quota,
    QuotaSource, Routing, RoutingStrategy, UreqTransport, UserAction,
};
use burn_core::{LimitsError, Paths, ProviderId, ProviderLimits};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::State;

pub const SOURCE: &str = "cliproxy";
type ProxyClient = Client<UreqTransport, Secrets>;
type Result<T> = std::result::Result<T, String>;

#[cfg(windows)]
fn secrets() -> Secrets {
    Secrets
}

#[cfg(not(windows))]
fn secrets() -> Secrets {
    Secrets::default()
}

pub struct Proxy(Mutex<Connection>, Arc<Mutex<View>>);

struct Connection {
    settings: PathBuf,
    endpoint: Option<Endpoint>,
    clients: HashMap<Endpoint, ProxyClient>,
    transport: UreqTransport,
    accounts: Vec<Account>,
    quotas: HashMap<String, QuotaRead>,
    login: Option<(LoginSession, Instant)>,
    process: Option<Child>,
    service: Option<(PathBuf, PathBuf)>,
    cached: Arc<Mutex<View>>,
}

struct QuotaRead {
    attempted: Instant,
    live: Option<Quota>,
}

#[derive(Clone, Debug, Serialize)]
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

#[derive(Clone, Debug, Serialize)]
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
            transport: UreqTransport::new(Duration::from_secs(2)),
            accounts: Vec::new(),
            quotas: HashMap::new(),
            login: None,
            process: None,
            service: None,
            cached: cached.clone(),
        };
        Arc::new(Self(Mutex::new(connection), cached))
    }

    /// Returns the last observed proxy status without sending any network request or probing ports.
    pub fn cached_view(&self) -> View {
        self.1.lock().unwrap().clone()
    }

    pub fn source(self: &Arc<Self>) -> AccountSource {
        let proxy = self.clone();
        AccountSource { id: SOURCE.into(), discover: Arc::new(move || proxy.discover()) }
    }

    fn discover(self: &Arc<Self>) -> std::result::Result<Vec<DiscoveredAccount>, LimitsError> {
        let mut connection = self.0.lock().unwrap();
        let Some(endpoint) = connection.endpoint else {
            return Ok(Vec::new());
        };
        connection.update_accounts().map_err(limit_error)?;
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
            self.cancel_login()?;
            if let Some(parent) = self.settings.parent() {
                std::fs::create_dir_all(parent).map_err(|_| "Could not save the proxy address")?;
            }
            std::fs::write(&self.settings, endpoint.base_url()).map_err(|_| "Could not save the proxy address")?;
            self.endpoint = Some(endpoint);
            self.accounts.clear();
            self.quotas.clear();
        }
        Ok(())
    }

    fn client(&mut self) -> std::result::Result<&ProxyClient, CliProxyError> {
        let endpoint = self.endpoint.ok_or(CliProxyError::NotRunning)?;
        Ok(self.clients.entry(endpoint).or_insert_with(|| Client::new(endpoint, UreqTransport::default(), secrets())))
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
                self.quotas.retain(|key, _| accounts.iter().any(|account| account_key(account) == key));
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

    fn quota(
        &mut self,
        endpoint: Endpoint,
        account: &Account,
        provider: ProviderId,
    ) -> std::result::Result<ProviderLimits, LimitsError> {
        if self.endpoint != Some(endpoint) || !self.accounts.iter().any(|item| item == account) {
            return Err(LimitsError::NotConnected);
        }
        if account.requires_sign_in {
            return Err(LimitsError::TokenExpired);
        }
        if account.disabled {
            return Err(LimitsError::BadResponse);
        }
        let key = account_key(account);
        let old = self.quotas.get(key);
        let observed = cliproxy::observed_quota(account);
        let freshest = |live: Option<&Quota>| observed.iter().chain(live).max_by_key(|quota| quota.fetched_at).cloned();
        let quota = if let Some(read) = old.filter(|read| read.attempted.elapsed() < Duration::from_secs(600)) {
            freshest(read.live.as_ref()).ok_or(LimitsError::BadResponse)?
        } else {
            let previous = old.and_then(|read| read.live.clone());
            let result = self.client().and_then(|client| client.quota(account));
            let live = result.as_ref().ok().filter(|quota| quota.source == QuotaSource::Live).cloned().or(previous);
            self.quotas.insert(key.to_owned(), QuotaRead { attempted: Instant::now(), live });
            result.map_err(limit_error)?
        };
        Ok(ProviderLimits { provider, plan: quota.plan, windows: quota.windows, fetched_at: quota.fetched_at })
    }

    fn refresh(&mut self, address: Option<String>, config: Option<PathBuf>) -> Result<View> {
        if let Some(address) = address.filter(|value| !value.trim().is_empty()) {
            let endpoint = Endpoint::parse(&address).ok_or("Use a local address, such as 127.0.0.1:8317")?;
            cliproxy::probe(&endpoint, &self.transport).map_err(proxy_error)?;
            self.select(endpoint)?;
        } else {
            let hint = config.as_deref().and_then(|path| ConfigHint::read(&[path]));
            if hint.as_ref().is_some_and(|hint| hint.tls_enabled) {
                return Err("Burn supports a local HTTP listener. This config enables TLS.".into());
            }
            let found = self
                .endpoint
                .filter(|endpoint| cliproxy::probe(endpoint, &self.transport).is_ok())
                .or_else(|| cliproxy::discover(hint.as_ref(), &self.transport));
            if let Some(endpoint) = found {
                self.select(endpoint)?;
            } else {
                return Ok(self.view("notRunning", None, None));
            }
        }
        Ok(self.status())
    }

    fn status(&mut self) -> View {
        let result = self.client().and_then(|client| client.server_info());
        match result.and_then(|server| {
            self.update_accounts()?;
            Ok(server.version)
        }) {
            Ok(version) => self.view("connected", version, None),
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

    fn find(&mut self, key: &str) -> Result<Account> {
        self.update_accounts().map_err(proxy_error)?;
        self.accounts
            .iter()
            .find(|account| provider_id(&account.provider).is_some() && account_key(account) == key)
            .cloned()
            .ok_or_else(|| "This account is no longer available".into())
    }

    fn cancel_login(&mut self) -> Result<()> {
        if let Some((session, _)) = self.login.take() {
            self.client()
                .and_then(|client| client.cancel_login(&session.state, &UserAction::confirmed("Cancel sign-in")))
                .map_err(proxy_error)?;
        }
        Ok(())
    }

    fn start(&mut self, executable: PathBuf, config: PathBuf) -> Result<()> {
        if self.process.as_mut().is_some_and(|child| matches!(child.try_wait(), Ok(None))) {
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
        let hint = ConfigHint::read(&[&config]);
        if hint.as_ref().is_some_and(|hint| hint.tls_enabled) {
            return Err("Burn supports a local HTTP listener. This config enables TLS.".into());
        }
        if cliproxy::discover(hint.as_ref(), &self.transport).is_some() {
            return Err("CLIProxyAPI is already running. Connect to it instead.".into());
        }
        let mut command = Command::new(&executable);
        command
            .arg("-config")
            .arg(&config)
            .current_dir(config.parent().unwrap())
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        self.process = Some(command.spawn().map_err(|_| "Could not start CLIProxyAPI")?);
        self.service = Some((executable, config));
        Ok(())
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
                cliproxy::probe(&endpoint, &self.transport).map_err(proxy_error)?;
                self.client().and_then(|client| client.store_management_key(&key, &action)).map_err(proxy_error)?;
                self.quotas.clear();
                json!(self.status())
            }
            Request::ForgetKey => {
                self.cancel_login()?;
                self.client().and_then(|client| client.remove_management_key(&action)).map_err(proxy_error)?;
                self.accounts.clear();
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
                        json!("done")
                    }
                    Ok(LoginStatus::Failed(_)) => {
                        self.login = None;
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
            Request::Start { executable, config } => {
                self.start(executable, config)?;
                json!(self.view("starting", None, None))
            }
            Request::Stop => {
                self.stop()?;
                json!(self.view("notRunning", None, None))
            }
            Request::Restart => {
                let (executable, config) = self.service.clone().ok_or("Burn did not start CLIProxyAPI")?;
                self.stop()?;
                self.start(executable, config)?;
                json!(self.view("starting", None, None))
            }
        })
    }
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
}
