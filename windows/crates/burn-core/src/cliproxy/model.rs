//! Types of the CLIProxyAPI client. Mirrors `Sources/Burn/CLIProxy/CLIProxyModels.swift`.

use crate::limits::http::json_f64;
use crate::model::LimitWindow;
use serde_json::Value;
use std::collections::BTreeMap;
use std::fmt;

/// Failures talking to a local CLIProxyAPI. Messages never carry the management key, tokens or
/// response bodies; `Server` text comes from the proxy's own short `error` field.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CliProxyError {
    NotRunning,
    TimedOut,
    Transport(String),
    /// Something answers, but not CLIProxyAPI.
    NotCliProxy,
    NonLoopback,
    /// The proxy answered with a redirect; it was not followed so the key is not replayed.
    RedirectRefused,
    BadResponse,
    MissingKey,
    InvalidKey,
    /// The proxy rejected the key. It is not sent again until the user stores a new one.
    Unauthorized,
    /// The proxy banned this client's IP after repeated failures, until the time it reported.
    Locked(String),
    /// `management.secret-key` (legacy `remote-management.secret-key`) is empty in the proxy config.
    ManagementKeyNotSet,
    /// Management routes are absent: no key configured, Home mode, or no v8 API.
    ManagementUnavailable,
    Forbidden(String),
    NotFound(String),
    /// The config changed since it was read (412) or during the write (409).
    Conflict,
    Http(u16, String),
    QuotaUnsupported,
    /// The provider rejected the account's token during a quota read.
    AccountUnauthorized,
    Upstream(u16),
    /// The login URL the proxy returned is not the provider's sign-in page.
    UntrustedLoginUrl,
    InvalidArgument(String),
    SecretStore(String),
}

impl fmt::Display for CliProxyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        use CliProxyError::*;
        match self {
            NotRunning => write!(f, "CLIProxyAPI is not running"),
            TimedOut => write!(f, "CLIProxyAPI did not answer in time"),
            Transport(_) => write!(f, "Connection to CLIProxyAPI failed"),
            NotCliProxy => write!(f, "The service on this port is not CLIProxyAPI"),
            NonLoopback => write!(f, "Only CLIProxyAPI on this computer is supported"),
            RedirectRefused => write!(f, "CLIProxyAPI answered with a redirect, which Burn does not follow"),
            BadResponse => write!(f, "Unexpected response from CLIProxyAPI"),
            MissingKey => write!(f, "Add the CLIProxyAPI management key"),
            InvalidKey => write!(f, "That management key is not valid"),
            Unauthorized => write!(f, "CLIProxyAPI rejected the management key"),
            Locked(m) | Forbidden(m) | NotFound(m) | InvalidArgument(m) => write!(f, "{m}"),
            ManagementKeyNotSet => write!(f, "Set a management key in the CLIProxyAPI config first"),
            ManagementUnavailable => write!(f, "CLIProxyAPI management is turned off"),
            Conflict => write!(f, "CLIProxyAPI settings changed meanwhile, try again"),
            Http(code, m) if m.is_empty() => write!(f, "CLIProxyAPI request failed ({code})"),
            Http(_, m) => write!(f, "{m}"),
            QuotaUnsupported => write!(f, "No limits available for this account"),
            AccountUnauthorized => write!(f, "Sign in to this account again"),
            Upstream(code) => write!(f, "Provider request failed ({code})"),
            UntrustedLoginUrl => write!(f, "CLIProxyAPI returned an unexpected sign-in address"),
            SecretStore(_) => write!(f, "Secure storage is not available"),
        }
    }
}

impl std::error::Error for CliProxyError {}

/// The proxy's short `error` text, without control characters and capped.
pub(crate) fn server_message(body: &[u8]) -> String {
    let Ok(v) = serde_json::from_slice::<Value>(body) else { return String::new() };
    clean(v.get("error").and_then(Value::as_str).unwrap_or(""))
}

pub(crate) fn clean(text: &str) -> String {
    text.chars().filter(|c| !c.is_control()).collect::<String>().trim().chars().take(160).collect()
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Provider {
    Claude,
    Codex,
    Antigravity,
    Other(String),
}

impl Provider {
    pub fn parse(raw: &str) -> Provider {
        match raw.trim().to_lowercase().as_str() {
            "claude" | "anthropic" => Provider::Claude,
            "codex" | "openai" => Provider::Codex,
            "antigravity" => Provider::Antigravity,
            other => Provider::Other(other.to_string()),
        }
    }

    /// Provider id in CLIProxyAPI's API.
    pub fn api_name(&self) -> &str {
        match self {
            Provider::Claude => "claude",
            Provider::Codex => "codex",
            Provider::Antigravity => "antigravity",
            Provider::Other(raw) => raw,
        }
    }
}

/// Marks a write as the direct result of something the user did (a click, a confirmed dialog).
/// Every call that changes the proxy needs one; background refresh code must never make one.
#[derive(Clone, Debug)]
pub struct UserAction {
    reason: String,
}

impl UserAction {
    pub fn confirmed(reason: &str) -> Self {
        UserAction { reason: reason.to_string() }
    }

    pub fn reason(&self) -> &str {
        &self.reason
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ServerInfo {
    pub server_id: Option<String>,
    pub version: Option<String>,
    pub commit: Option<String>,
    pub build_date: Option<String>,
}

/// One proxy credential. Only non-secret fields are kept: the API never returns tokens, and the
/// file path and raw JSON are dropped.
#[derive(Clone, Debug, PartialEq)]
pub struct Account {
    /// Stable file name, used for writes.
    pub name: String,
    /// Runtime index, used by quota reads, cooldown reset and affinity release.
    pub auth_index: String,
    pub auth_id: String,
    pub provider: Provider,
    pub label: Option<String>,
    pub email: Option<String>,
    pub account_type: Option<String>,
    pub status: String,
    pub status_message: Option<String>,
    pub disabled: bool,
    pub unavailable: bool,
    pub requires_sign_in: bool,
    pub quota_blocked: bool,
    /// Epoch milliseconds.
    pub next_retry_after: Option<i64>,
    pub last_refresh: Option<i64>,
    pub codex_plan: Option<String>,
    /// Sent as `ChatGPT-Account-Id` on Codex quota reads. Not a secret.
    pub chatgpt_account_id: Option<String>,
    pub claude_organization_type: Option<String>,
    pub claude_rate_limit_tier: Option<String>,
    pub project_id: Option<String>,
    pub priority: Option<i64>,
    pub weight: Option<i64>,
    /// Quota headers the proxy saw last (Claude, Codex), names lowercased.
    pub quota_signals: BTreeMap<String, String>,
    pub quota_observed_at: Option<i64>,
}

fn s(v: Option<&Value>) -> Option<String> {
    v.and_then(Value::as_str).map(str::trim).filter(|t| !t.is_empty()).map(String::from)
}

fn b(v: Option<&Value>) -> bool {
    v.and_then(Value::as_bool).unwrap_or(false)
}

pub(crate) fn date_ms(v: Option<&Value>) -> Option<i64> {
    v.and_then(Value::as_str).and_then(crate::limits::http::parse_iso_ms)
}

impl Account {
    pub fn from_json(j: &Value) -> Option<Account> {
        let name = s(j.get("name")).or_else(|| s(j.get("id")))?;
        let claims = j.get("id_token");
        let quota = j.get("quota");
        let quota_signals = quota
            .and_then(|q| q.get("signals"))
            .and_then(Value::as_object)
            .map(|m| m.iter().filter_map(|(k, v)| Some((k.to_lowercase(), v.as_str()?.to_string()))).collect())
            .unwrap_or_default();
        Some(Account {
            auth_index: s(j.get("auth_index")).unwrap_or_default(),
            auth_id: s(j.get("id")).unwrap_or_else(|| name.clone()),
            provider: Provider::parse(&s(j.get("provider")).or_else(|| s(j.get("type"))).unwrap_or_default()),
            label: s(j.get("label")),
            email: s(j.get("email")),
            account_type: s(j.get("account_type")),
            status: s(j.get("status")).unwrap_or_else(|| "unknown".into()),
            status_message: s(j.get("status_message")),
            disabled: b(j.get("disabled")),
            unavailable: b(j.get("unavailable")),
            requires_sign_in: b(j.get("requires_sign_in")),
            quota_blocked: b(j.get("quota_blocked")),
            next_retry_after: date_ms(j.get("next_retry_after")),
            last_refresh: date_ms(j.get("last_refresh")),
            codex_plan: s(claims.and_then(|c| c.get("plan_type"))),
            chatgpt_account_id: s(claims.and_then(|c| c.get("chatgpt_account_id"))),
            claude_organization_type: s(j.get("organization_type")),
            claude_rate_limit_tier: s(j.get("rate_limit_tier")),
            project_id: s(j.get("project_id")),
            priority: json_f64(j.get("priority")).map(|v| v as i64),
            weight: json_f64(j.get("weight")).map(|v| v as i64),
            quota_signals,
            quota_observed_at: date_ms(quota.and_then(|q| q.get("observed_at"))),
            name,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Model {
    pub id: String,
    pub display_name: Option<String>,
    pub owned_by: Option<String>,
}

impl Model {
    pub fn from_json(j: &Value) -> Option<Model> {
        Some(Model { id: s(j.get("id"))?, display_name: s(j.get("display_name")), owned_by: s(j.get("owned_by")) })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum QuotaSource {
    /// Read now from the provider through the proxy.
    Live,
    /// Rate-limit headers the proxy saw on its last request with this account.
    Observed,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Quota {
    pub plan: Option<String>,
    pub windows: Vec<LimitWindow>,
    pub source: QuotaSource,
    pub fetched_at: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LoginStatus {
    Waiting,
    Completed { auth_id: Option<String> },
    Failed(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoginSession {
    pub provider: Provider,
    /// The provider's sign-in page, checked against its expected host.
    pub url: String,
    pub state: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RoutingStrategy {
    RoundRobin,
    WeightedRoundRobin,
    FillFirst,
}

impl RoutingStrategy {
    /// Mirrors the proxy's `normalizeRoutingStrategy`, aliases included.
    pub fn normalize(raw: &str) -> Option<Self> {
        match raw.trim().to_lowercase().as_str() {
            "" | "round-robin" | "roundrobin" | "rr" => Some(RoutingStrategy::RoundRobin),
            "weighted-round-robin" | "weightedroundrobin" | "wrr" => Some(RoutingStrategy::WeightedRoundRobin),
            "fill-first" | "fillfirst" | "ff" => Some(RoutingStrategy::FillFirst),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            RoutingStrategy::RoundRobin => "round-robin",
            RoutingStrategy::WeightedRoundRobin => "weighted-round-robin",
            RoutingStrategy::FillFirst => "fill-first",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Routing {
    /// None when the config holds a value this client does not know.
    pub strategy: Option<RoutingStrategy>,
    pub session_affinity: bool,
    pub session_affinity_ttl: Option<String>,
    /// Strong ETag of the config; pass it back on writes to avoid overwriting other changes.
    pub etag: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AffinityRelease {
    pub removed: i64,
    pub active: bool,
}
