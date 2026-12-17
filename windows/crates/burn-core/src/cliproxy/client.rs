//! Management API v8 client. Blocking; call from a worker thread. Mirrors `CLIProxyClient.swift`.

use super::endpoint::Endpoint;
use super::model::*;
use super::quota::{self, UpstreamCall};
use super::secret::{SecretStore, validate_key};
use super::transport::{Request, Response, Transport};
use crate::limits::http::{json_f64, now_ms};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// Sign-in hosts per provider, from CLIProxyAPI's OAuth constants. A local process posing as the
/// proxy cannot make Burn open anything else.
const LOGIN_HOSTS: &[(&str, &str)] =
    &[("claude", "claude.ai"), ("codex", "auth.openai.com"), ("antigravity", "accounts.google.com")];

#[derive(Default)]
struct Rejection {
    /// SHA-256 of every key the proxy rejected. None is sent again: five failures ban this client
    /// for 30 minutes. A different key (the user stored a new one) is tried once.
    digests: HashSet<[u8; 32]>,
    /// The proxy's IP ban, which covers every key until it runs out.
    ban: Option<(Instant, String)>,
}

pub struct Client<T: Transport, S: SecretStore> {
    pub endpoint: Endpoint,
    transport: T,
    secrets: S,
    rejection: Mutex<Rejection>,
    now: Box<dyn Fn() -> Instant + Send + Sync>,
}

impl<T: Transport, S: SecretStore> Client<T, S> {
    pub fn new(endpoint: Endpoint, transport: T, secrets: S) -> Self {
        Self::with_clock(endpoint, transport, secrets, Instant::now)
    }

    pub fn with_clock(
        endpoint: Endpoint,
        transport: T,
        secrets: S,
        now: impl Fn() -> Instant + Send + Sync + 'static,
    ) -> Self {
        Client { endpoint, transport, secrets, rejection: Mutex::new(Rejection::default()), now: Box::new(now) }
    }

    // Key

    /// Stores a management key from the user. An IP ban applies to every key.
    pub fn store_management_key(&self, key: &str, _action: &UserAction) -> Result<(), CliProxyError> {
        self.secrets.set_management_key(&validate_key(key)?, &self.endpoint)?;
        Ok(())
    }

    pub fn remove_management_key(&self, _action: &UserAction) -> Result<(), CliProxyError> {
        self.secrets.remove_management_key(&self.endpoint)?;
        Ok(())
    }

    pub fn has_management_key(&self) -> bool {
        matches!(self.secrets.management_key(&self.endpoint), Ok(Some(_)))
    }

    /// True while the proxy's IP ban lasts. Nothing is sent until then, whatever the key.
    pub fn is_locked(&self) -> bool {
        self.rejection.lock().unwrap().ban.as_ref().is_some_and(|(until, _)| (self.now)() < *until)
    }

    // Reads

    pub fn server_info(&self) -> Result<ServerInfo, CliProxyError> {
        let r = self.call("GET", "/v8/management/server/server-id", &[], None)?;
        let j = object(&r)?;
        let header = |n: &str| r.header(n).map(String::from);
        Ok(ServerInfo {
            server_id: j
                .get("server-id")
                .and_then(Value::as_str)
                .map(String::from)
                .or_else(|| header("x-cpa-server-id")),
            version: header("x-cpa-version"),
            commit: header("x-cpa-commit"),
            build_date: header("x-cpa-build-date"),
        })
    }

    pub fn accounts(&self) -> Result<Vec<Account>, CliProxyError> {
        let j = object(&self.call("GET", "/v8/management/credentials", &[], None)?)?;
        Ok(list(&j, "files").iter().filter_map(Account::from_json).collect())
    }

    /// Models this account serves right now.
    pub fn models(&self, account: &Account) -> Result<Vec<Model>, CliProxyError> {
        let j = object(&self.call("GET", "/v8/management/credentials/models", &[("name", &account.name)], None)?)?;
        Ok(list(&j, "models").iter().filter_map(Model::from_json).collect())
    }

    /// The proxy's model catalog for a provider, independent of any account.
    pub fn model_catalog(&self, provider: &Provider) -> Result<Vec<Model>, CliProxyError> {
        // The name may come from the server (`Other`), so it must not be able to change the path.
        let channel = provider.api_name();
        if channel.is_empty()
            || channel.len() > 64
            || !channel.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        {
            return Err(CliProxyError::InvalidArgument("Unknown provider".into()));
        }
        let path = format!("/v8/management/routing/model-definitions/{channel}");
        let j = object(&self.call("GET", &path, &[], None)?)?;
        Ok(list(&j, "models").iter().filter_map(Model::from_json).collect())
    }

    /// Reads the account's limits from its provider through the proxy.
    pub fn quota(&self, account: &Account) -> Result<Quota, CliProxyError> {
        let calls = quota::quota_calls(account);
        if calls.is_empty() || account.auth_index.is_empty() {
            return Err(CliProxyError::QuotaUnsupported);
        }
        let mut last = CliProxyError::BadResponse;
        for call in &calls {
            let requested_at = now_ms();
            let wrapper = match self.call_json("POST", "/v8/management/requests/api-call", &[], api_call(account, call))
            {
                Ok(r) => object(&r)?,
                // Try the alternate provider route for call failures. Management failures still return.
                Err(e @ CliProxyError::Http(..)) => {
                    last = e;
                    continue;
                }
                Err(e) => return Err(e),
            };
            match quota::upstream_status(&wrapper) {
                200 => {}
                401 | 403 => return Err(CliProxyError::AccountUnauthorized),
                code => {
                    last = CliProxyError::Upstream(code);
                    continue;
                }
            }
            let inner = wrapper.get("body").and_then(Value::as_str).and_then(|b| serde_json::from_str::<Value>(b).ok());
            if let Some(q) = inner.and_then(|i| quota::parse_live(&i, account, call, requested_at)) {
                return Ok(q);
            }
            last = CliProxyError::BadResponse;
        }
        Err(last)
    }

    pub fn routing(&self) -> Result<Routing, CliProxyError> {
        match self.call("GET", "/v8/management/config/routing", &[], None) {
            Ok(r) => {
                let j = object(&r)?;
                Ok(Routing {
                    strategy: RoutingStrategy::normalize(j.get("strategy").and_then(Value::as_str).unwrap_or("")),
                    session_affinity: j.get("session-affinity").and_then(Value::as_bool).unwrap_or(false),
                    session_affinity_ttl: j
                        .get("session-affinity-ttl")
                        .and_then(Value::as_str)
                        .filter(|t| !t.is_empty())
                        .map(String::from),
                    etag: r.header("etag").map(String::from),
                })
            }
            // No `routing` section in the file: the proxy runs on its defaults.
            Err(CliProxyError::NotFound(_)) => Ok(Routing {
                strategy: Some(RoutingStrategy::RoundRobin),
                session_affinity: false,
                session_affinity_ttl: None,
                etag: None,
            }),
            Err(e) => Err(e),
        }
    }

    pub fn login_status(&self, state: &str) -> Result<LoginStatus, CliProxyError> {
        validate_state(state)?;
        let j = object(&self.call("GET", "/v8/management/oauth/status", &[("state", state)], None)?)?;
        match j.get("status").and_then(Value::as_str) {
            Some("ok") => {
                Ok(LoginStatus::Completed { auth_id: j.get("auth_id").and_then(Value::as_str).map(String::from) })
            }
            Some("wait") => Ok(LoginStatus::Waiting),
            Some("error") => {
                let m = clean(j.get("error").and_then(Value::as_str).unwrap_or(""));
                Ok(LoginStatus::Failed(if m.is_empty() { "Sign-in failed".into() } else { m }))
            }
            _ => Err(CliProxyError::BadResponse),
        }
    }

    // Writes (user actions only)

    /// Starts a provider sign-in in the proxy. Open `url` in the browser, then poll
    /// `login_status`. With `recovering`, the proxy only accepts the same account.
    pub fn start_login(
        &self,
        provider: &Provider,
        recovering: Option<&Account>,
        _action: &UserAction,
    ) -> Result<LoginSession, CliProxyError> {
        let api = provider.api_name();
        let Some((_, host)) = LOGIN_HOSTS.iter().find(|(p, _)| *p == api) else {
            return Err(CliProxyError::InvalidArgument("Sign-in is not supported for this provider".into()));
        };
        // `is_webui` makes the proxy listen for the provider's fixed localhost callback and
        // forward it to itself, which a desktop app on the same machine needs.
        let mut body = json!({ "provider": api, "is_webui": true });
        if let Some(a) = recovering {
            body["name"] = json!(a.name);
        }
        let j = object(&self.call_json("POST", "/v8/management/oauth/auth-url", &[], body)?)?;
        let state = j.get("state").and_then(Value::as_str).ok_or(CliProxyError::BadResponse)?;
        validate_state(state).map_err(|_| CliProxyError::BadResponse)?;
        let url = j.get("url").and_then(Value::as_str).ok_or(CliProxyError::BadResponse)?;
        if login_host(url).as_deref() != Some(*host) {
            return Err(CliProxyError::UntrustedLoginUrl);
        }
        Ok(LoginSession { provider: provider.clone(), url: url.to_string(), state: state.to_string() })
    }

    pub fn cancel_login(&self, state: &str, _action: &UserAction) -> Result<(), CliProxyError> {
        validate_state(state)?;
        self.call("DELETE", "/v8/management/oauth/session", &[("state", state)], None).map(drop)
    }

    pub fn set_disabled(&self, disabled: bool, account: &Account, _action: &UserAction) -> Result<(), CliProxyError> {
        let mut body = json!({ "name": credential_name(account)?, "disabled": disabled });
        if !account.auth_index.is_empty() {
            body["auth_index"] = json!(account.auth_index);
        }
        self.call_json("PATCH", "/v8/management/credentials/status", &[], body).map(drop)
    }

    /// Deletes one credential file from the proxy. Never sends `all`.
    pub fn delete(&self, account: &Account, _action: &UserAction) -> Result<(), CliProxyError> {
        let name = credential_name(account)?;
        self.call("DELETE", "/v8/management/credentials", &[("name", &name)], None).map(drop)
    }

    /// Sets routing priority and/or weight. Only these two fields are ever patched; the endpoint
    /// accepts arbitrary metadata otherwise.
    pub fn set_routing(
        &self,
        priority: Option<i64>,
        weight: Option<i64>,
        account: &Account,
        _action: &UserAction,
    ) -> Result<(), CliProxyError> {
        let mut body = json!({ "name": credential_name(account)? });
        if let Some(p) = priority {
            body["priority"] = json!(p);
        }
        if let Some(w) = weight {
            if !(0..=1_000_000).contains(&w) {
                return Err(CliProxyError::InvalidArgument("Weight must be 0 to 1000000".into()));
            }
            body["weight"] = json!(w);
        }
        if priority.is_none() && weight.is_none() {
            return Ok(());
        }
        self.call_json("PATCH", "/v8/management/credentials/fields", &[], body).map(drop)
    }

    pub fn reset_cooldown(&self, account: &Account, _action: &UserAction) -> Result<(), CliProxyError> {
        if account.auth_index.is_empty() {
            return Err(CliProxyError::InvalidArgument("Account has no index".into()));
        }
        let body = json!({ "auth_index": account.auth_index });
        self.call_json("POST", "/v8/management/routing/cooldown/reset", &[], body).map(drop)
    }

    /// Saves the routing strategy. Pass the `etag` from `routing()` so a change made meanwhile
    /// is reported as `Conflict` instead of overwritten. Returns the new ETag.
    /// The first v8 config write migrates the proxy's config file to the v8 layout.
    pub fn set_strategy(
        &self,
        strategy: RoutingStrategy,
        etag: Option<&str>,
        _action: &UserAction,
    ) -> Result<Option<String>, CliProxyError> {
        self.write_config("/v8/management/config/routing/strategy", json!(strategy.as_str()), etag)
    }

    pub fn set_session_affinity(
        &self,
        enabled: bool,
        etag: Option<&str>,
        _action: &UserAction,
    ) -> Result<Option<String>, CliProxyError> {
        self.write_config("/v8/management/config/routing/session-affinity", json!(enabled), etag)
    }

    /// `ttl` is a Go duration such as `30m`, `1h` or `2h30m`.
    pub fn set_session_affinity_ttl(
        &self,
        ttl: &str,
        etag: Option<&str>,
        _action: &UserAction,
    ) -> Result<Option<String>, CliProxyError> {
        if !is_go_duration(ttl) {
            return Err(CliProxyError::InvalidArgument("Use a duration such as 30m or 1h".into()));
        }
        self.write_config("/v8/management/config/routing/session-affinity-ttl", json!(ttl), etag)
    }

    /// Releases every session pinned to this account.
    pub fn release_affinity_of(
        &self,
        account: &Account,
        _action: &UserAction,
    ) -> Result<AffinityRelease, CliProxyError> {
        let name;
        let query: [(&str, &str); 1] = if account.auth_index.is_empty() {
            name = credential_name(account)?;
            [("name", &name)]
        } else {
            [("auth_index", &account.auth_index)]
        };
        affinity(&self.call("DELETE", "/v8/management/routing/session-affinity", &query, None)?)
    }

    pub fn release_affinity_session(
        &self,
        session_id: &str,
        _action: &UserAction,
    ) -> Result<AffinityRelease, CliProxyError> {
        let id = session_id.trim();
        if id.is_empty() || id.len() > 512 {
            return Err(CliProxyError::InvalidArgument("Invalid session id".into()));
        }
        affinity(&self.call("DELETE", "/v8/management/routing/session-affinity", &[("session_id", id)], None)?)
    }

    // Plumbing

    fn write_config(&self, path: &str, value: Value, etag: Option<&str>) -> Result<Option<String>, CliProxyError> {
        let mut headers = vec![("Content-Type".to_string(), "application/json".to_string())];
        if let Some(e) = etag {
            headers.push(("If-Match".into(), e.into()));
        }
        let r = self.send("PUT", path, &[], Some(value.to_string().into_bytes()), headers)?;
        Ok(r.header("etag").map(String::from))
    }

    fn call_json(
        &self,
        method: &'static str,
        path: &str,
        query: &[(&str, &str)],
        body: Value,
    ) -> Result<Response, CliProxyError> {
        let headers = vec![("Content-Type".to_string(), "application/json".to_string())];
        self.send(method, path, query, Some(body.to_string().into_bytes()), headers)
    }

    fn call(
        &self,
        method: &'static str,
        path: &str,
        query: &[(&str, &str)],
        body: Option<Vec<u8>>,
    ) -> Result<Response, CliProxyError> {
        self.send(method, path, query, body, Vec::new())
    }

    fn send(
        &self,
        method: &'static str,
        path: &str,
        query: &[(&str, &str)],
        body: Option<Vec<u8>>,
        mut headers: Vec<(String, String)>,
    ) -> Result<Response, CliProxyError> {
        // Held for the whole call: a queued call sees the previous answer before it sends the
        // same key, so a wrong key costs one failed attempt instead of one per caller.
        let mut rejection = self.rejection.lock().unwrap();
        let key = validate_key(&self.secrets.management_key(&self.endpoint)?.ok_or(CliProxyError::MissingKey)?)?;
        let digest: [u8; 32] = Sha256::digest(key.as_bytes()).into();
        if rejection.digests.contains(&digest) {
            return Err(CliProxyError::Unauthorized);
        }
        if let Some((until, message)) = &rejection.ban
            && (self.now)() < *until
        {
            return Err(CliProxyError::Locked(message.clone()));
        }
        rejection.ban = None;
        headers.push(("Authorization".into(), format!("Bearer {key}")));
        headers.push(("Accept".into(), "application/json".into()));
        let request = Request { method, url: self.endpoint.url(path, query), headers, body };
        let r = self.transport.send(&request)?;
        match r.status {
            200..=299 => Ok(r),
            401 => {
                rejection.digests.insert(digest);
                Err(CliProxyError::Unauthorized)
            }
            403 => {
                let m = server_message(&r.body);
                if m.contains("key not set") {
                    return Err(CliProxyError::ManagementKeyNotSet);
                }
                if m.starts_with("IP banned") {
                    rejection.ban = Some(((self.now)() + ban_duration(&m), m.clone()));
                    return Err(CliProxyError::Locked(m));
                }
                Err(CliProxyError::Forbidden(if m.is_empty() { "CLIProxyAPI refused the request".into() } else { m }))
            }
            // A missing route (management off) has no JSON body; a missing item has `error`.
            404 => {
                let m = server_message(&r.body);
                Err(if m.is_empty() { CliProxyError::ManagementUnavailable } else { CliProxyError::NotFound(m) })
            }
            409 | 412 => Err(CliProxyError::Conflict),
            code => Err(CliProxyError::Http(code, server_message(&r.body))),
        }
    }
}

/// How long an IP ban lasts. v8.1.28 reports the remaining time as a Go duration rounded to whole
/// seconds (`29m59s`, `45s`); anything else counts as the full 30 minutes.
fn ban_duration(message: &str) -> Duration {
    fn number(digits: &str) -> Option<u64> {
        (!digits.is_empty() && digits.len() <= 2 && digits.bytes().all(|b| b.is_ascii_digit()))
            .then(|| digits.parse().ok())
            .flatten()
    }
    fn seconds(message: &str) -> Option<u64> {
        let value = message.split_once("Try again in ")?.1.strip_suffix('s')?;
        let (minutes, seconds) = value.split_once('m').unwrap_or(("0", value));
        let (minutes, seconds) = (number(minutes)?, number(seconds)?);
        (minutes <= 30 && seconds < 60).then_some(minutes * 60 + seconds + 1)
    }
    Duration::from_secs(seconds(message).unwrap_or(1800))
}

fn api_call(account: &Account, call: &UpstreamCall) -> Value {
    let header: serde_json::Map<String, Value> = call.headers.iter().map(|(k, v)| (k.to_string(), json!(v))).collect();
    let mut payload =
        json!({ "auth_index": account.auth_index, "method": call.method, "url": call.url, "header": header });
    if let Some(b) = &call.body {
        payload["data"] = json!(b);
    }
    payload
}

fn object(r: &Response) -> Result<Value, CliProxyError> {
    match serde_json::from_slice::<Value>(&r.body) {
        Ok(v) if v.is_object() => Ok(v),
        _ => Err(CliProxyError::BadResponse),
    }
}

fn list<'a>(j: &'a Value, key: &str) -> &'a [Value] {
    j.get(key).and_then(Value::as_array).map(Vec::as_slice).unwrap_or(&[])
}

fn affinity(r: &Response) -> Result<AffinityRelease, CliProxyError> {
    let j = object(r)?;
    Ok(AffinityRelease {
        removed: json_f64(j.get("removed")).map(|v| v as i64).unwrap_or(0),
        active: j.get("active").and_then(Value::as_bool).unwrap_or(false),
    })
}

fn validate_state(state: &str) -> Result<(), CliProxyError> {
    let ok = !state.is_empty()
        && state.len() <= 512
        && state.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~'));
    if ok { Ok(()) } else { Err(CliProxyError::InvalidArgument("Invalid sign-in session".into())) }
}

fn credential_name(account: &Account) -> Result<String, CliProxyError> {
    let name = account.name.trim();
    if name.is_empty() || name == "*" || name.contains(['/', '\\']) {
        return Err(CliProxyError::InvalidArgument("Invalid account name".into()));
    }
    Ok(name.to_string())
}

/// Lowercased host of an `https://` URL without credentials, else None.
fn login_host(url: &str) -> Option<String> {
    let rest = url.get(..8).filter(|s| s.eq_ignore_ascii_case("https://")).map(|_| &url[8..])?;
    let authority = rest.split(['/', '?', '#']).next()?;
    if authority.contains('@') || authority.is_empty() {
        return None;
    }
    let host = authority.split(':').next()?;
    Some(host.to_ascii_lowercase())
}

/// Go `time.ParseDuration` syntax without sign: one or more `<number><unit>`.
fn is_go_duration(s: &str) -> bool {
    let mut rest = s;
    if rest.is_empty() {
        return false;
    }
    while !rest.is_empty() {
        let digits = rest.bytes().take_while(|b| b.is_ascii_digit() || *b == b'.').count();
        if digits == 0 || rest[..digits].starts_with('.') || rest[..digits].matches('.').count() > 1 {
            return false;
        }
        rest = &rest[digits..];
        // Two-letter units come first so `ms` is not read as `m`.
        let Some(unit) = ["ns", "us", "µs", "ms", "s", "m", "h"].into_iter().find(|u| rest.starts_with(u)) else {
            return false;
        };
        rest = &rest[unit.len()..];
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn login_hosts_and_durations() {
        assert_eq!(login_host("https://auth.openai.com/oauth/authorize?x=1").as_deref(), Some("auth.openai.com"));
        assert_eq!(login_host("HTTPS://Claude.AI:443/oauth").as_deref(), Some("claude.ai"));
        assert_eq!(login_host("http://auth.openai.com/"), None);
        assert_eq!(login_host("https://user@auth.openai.com/"), None);
        assert!(is_go_duration("1h") && is_go_duration("2h30m") && is_go_duration("1.5h") && is_go_duration("300ms"));
        assert!(!is_go_duration("") && !is_go_duration("1 day") && !is_go_duration("h") && !is_go_duration("-1h"));
        assert!(!is_go_duration(".5h") && !is_go_duration("1..5h"));
        assert!(validate_state("s1-AbC_9").is_ok() && validate_state("a b").is_err() && validate_state("").is_err());
    }

    #[test]
    fn ban_duration_follows_the_proxy_message() {
        let banned =
            |rest: &str| ban_duration(&format!("IP banned due to too many failed attempts. Try again in {rest}"));
        assert_eq!(banned("29m59s"), Duration::from_secs(1800));
        assert_eq!(banned("45s"), Duration::from_secs(46));
        assert_eq!(banned("0s"), Duration::from_secs(1));
        assert_eq!(banned("31m0s"), Duration::from_secs(1800));
        assert_eq!(banned("1h0m0s"), Duration::from_secs(1800));
        assert_eq!(banned("+5s"), Duration::from_secs(1800));
        assert_eq!(ban_duration("IP banned"), Duration::from_secs(1800));
    }
}
