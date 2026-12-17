//! CLIProxyAPI client against a scripted fake proxy. Nothing goes on the network; the fixture
//! has the shape CLIProxyAPI 8.1.28 returns, with made-up identities. Mirrors the Mac app's
//! `CLIProxyClientTests.swift`.

use burn_core::cliproxy::*;
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::sync::{Arc, Mutex};

#[derive(Clone, Default)]
struct Reply {
    status: u16,
    headers: Vec<(&'static str, &'static str)>,
    body: Value,
}

fn ok(body: Value) -> Reply {
    Reply { status: 200, headers: vec![], body }
}

fn status(code: u16, body: Value) -> Reply {
    Reply { status: code, headers: vec![], body }
}

/// Answers by "METHOD /path" (last reply repeats) and records requests.
#[derive(Clone, Default)]
struct Fake {
    replies: Arc<Mutex<HashMap<String, VecDeque<Reply>>>>,
    requests: Arc<Mutex<Vec<Request>>>,
}

impl Fake {
    fn on(&self, route: &str, replies: Vec<Reply>) {
        self.replies.lock().unwrap().entry(route.into()).or_default().extend(replies);
    }

    fn requests(&self) -> Vec<Request> {
        self.requests.lock().unwrap().clone()
    }

    fn last(&self) -> Request {
        self.requests().pop().expect("no request")
    }

    fn last_json(&self) -> Value {
        serde_json::from_slice(self.last().body.as_deref().unwrap_or(b"null")).unwrap()
    }
}

fn path_and_query(url: &str) -> (String, Option<String>) {
    let rest = url.splitn(4, '/').nth(3).unwrap_or("");
    let (p, q) = match rest.split_once('?') {
        Some((p, q)) => (p, Some(q.to_string())),
        None => (rest, None),
    };
    (format!("/{p}"), q)
}

impl Transport for Fake {
    fn send(&self, request: &Request) -> Result<Response, CliProxyError> {
        self.requests.lock().unwrap().push(request.clone());
        let key = format!("{} {}", request.method, path_and_query(&request.url).0);
        let mut replies = self.replies.lock().unwrap();
        let queue = replies.get_mut(&key).ok_or(CliProxyError::NotRunning)?;
        let reply = if queue.len() > 1 { queue.pop_front().unwrap() } else { queue[0].clone() };
        let body = match &reply.body {
            Value::Null => Vec::new(),
            v => serde_json::to_vec(v).unwrap(),
        };
        let headers: BTreeMap<String, String> =
            reply.headers.iter().map(|(k, v)| (k.to_ascii_lowercase(), v.to_string())).collect();
        Ok(Response { status: reply.status, headers, body })
    }
}

fn fixture() -> Value {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/cliproxy/credentials.json");
    serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
}

fn client(fake: &Fake) -> Client<Fake, MemorySecretStore> {
    Client::new(Endpoint::default(), fake.clone(), MemorySecretStore::with_key("mgmt-key", Endpoint::default()))
}

fn accounts(fake: &Fake) -> Vec<Account> {
    fake.on("GET /v8/management/credentials", vec![ok(fixture())]);
    client(fake).accounts().unwrap()
}

fn action() -> UserAction {
    UserAction::confirmed("test")
}

#[test]
fn discovery_probes_public_routes_without_key() {
    let fake = Fake::default();
    fake.on("GET /healthz", vec![ok(json!({"status": "ok"}))]);
    fake.on("GET /", vec![ok(json!({"message": "CLI Proxy API Server"}))]);
    assert_eq!(discover(Some(&ConfigHint { port: Some(8317), tls_enabled: false }), &fake), Some(Endpoint::default()));
    let paths: Vec<String> = fake.requests().iter().map(|r| path_and_query(&r.url).0).collect();
    assert_eq!(paths, ["/healthz", "/"]);
    assert!(fake.requests().iter().all(|r| r.headers.is_empty()));
    assert_eq!(discover(Some(&ConfigHint { port: None, tls_enabled: true }), &fake), None);

    let other = Fake::default();
    other.on("GET /healthz", vec![ok(json!({"status": "ok"}))]);
    other.on("GET /", vec![ok(json!({"message": "nginx"}))]);
    assert_eq!(probe(&Endpoint::default(), &other), Err(CliProxyError::NotCliProxy));
}

#[test]
fn no_key_means_no_request() {
    let fake = Fake::default();
    let c = Client::new(Endpoint::default(), fake.clone(), MemorySecretStore::default());
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::MissingKey);
    assert!(fake.requests().is_empty());
}

#[test]
fn server_info_and_bearer_key() {
    let fake = Fake::default();
    fake.on(
        "GET /v8/management/server/server-id",
        vec![Reply {
            status: 200,
            headers: vec![("X-CPA-VERSION", "8.1.28"), ("X-CPA-COMMIT", "d5c7cba")],
            body: json!({"server-id": "20fb88e4-73ab-44db-b5b5-4e7120ba3368"}),
        }],
    );
    let info = client(&fake).server_info().unwrap();
    assert_eq!(info.version.as_deref(), Some("8.1.28"));
    assert_eq!(info.server_id.as_deref(), Some("20fb88e4-73ab-44db-b5b5-4e7120ba3368"));
    let r = fake.last();
    assert_eq!(r.header("Authorization"), Some("Bearer mgmt-key"));
    assert_eq!(r.url, "http://127.0.0.1:8317/v8/management/server/server-id");
    assert!(!format!("{r:?}").contains("mgmt-key"));
}

#[test]
fn rejected_key_is_not_retried_until_replaced() {
    let fake = Fake::default();
    fake.on(
        "GET /v8/management/credentials",
        vec![status(401, json!({"error": "invalid management key"})), ok(json!({"files": []}))],
    );
    let c = client(&fake);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Unauthorized);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Unauthorized);
    assert_eq!(fake.requests().len(), 1);
    c.store_management_key("right", &action()).unwrap();
    assert!(c.accounts().unwrap().is_empty());
    assert_eq!(fake.last().header("Authorization"), Some("Bearer right"));
}

#[test]
fn ban_and_management_states() {
    let fake = Fake::default();
    let msg = "IP banned due to too many failed attempts. Try again in 29m0s";
    fake.on("GET /v8/management/credentials", vec![status(403, json!({ "error": msg }))]);
    let c = client(&fake);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Locked(msg.into()));
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Locked(msg.into()));
    assert_eq!(fake.requests().len(), 1);

    let other = Fake::default();
    other.on("GET /v8/management/credentials", vec![status(403, json!({"error": "remote management key not set"}))]);
    other.on("GET /v8/management/server/server-id", vec![status(404, Value::Null)]);
    let c = client(&other);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::ManagementKeyNotSet);
    assert_eq!(c.server_info().unwrap_err(), CliProxyError::ManagementUnavailable);
}

#[test]
fn accounts_keep_only_non_secret_fields() {
    let list = accounts(&Fake::default());
    assert_eq!(list.len(), 4);
    let codex = &list[0];
    assert_eq!(codex.provider, Provider::Codex);
    assert_eq!(codex.auth_index, "a1b2c3");
    assert_eq!(codex.codex_plan.as_deref(), Some("pro"));
    assert_eq!(codex.chatgpt_account_id.as_deref(), Some("acct-123"));
    assert_eq!((codex.priority, codex.weight), (Some(2), Some(3)));
    assert_eq!(codex.last_refresh, Some(1_797_501_481_500));
    assert_eq!(codex.quota_signals.get("x-codex-primary-used-percent").map(String::as_str), Some("48"));
    let claude = &list[1];
    assert!(claude.unavailable && claude.quota_blocked);
    assert_eq!(claude.next_retry_after, Some(1_797_508_800_000));
    assert!(list[2].disabled && list[2].project_id.as_deref() == Some("proj-42"));
    assert_eq!(list[3].provider, Provider::Other("kimi".into()));
}

#[test]
fn models_per_account_and_catalog() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(0);
    fake.on(
        "GET /v8/management/credentials/models",
        vec![ok(json!({"models": [{"id": "gpt-5.5-codex", "display_name": "GPT-5.5 Codex", "owned_by": "openai"}, {"id": ""}]}))],
    );
    let models = client(&fake).models(&account).unwrap();
    assert_eq!(models.len(), 1);
    assert_eq!(models[0].display_name.as_deref(), Some("GPT-5.5 Codex"));
    assert_eq!(path_and_query(&fake.last().url).1.as_deref(), Some("name=codex-dev%40example.com-pro.json"));

    fake.on(
        "GET /v8/management/routing/model-definitions/antigravity",
        vec![ok(json!({"channel": "antigravity", "models": [{"id": "gemini-4-neon"}]}))],
    );
    let catalog = client(&fake).model_catalog(&Provider::Antigravity).unwrap();
    assert_eq!(catalog[0].id, "gemini-4-neon");
    let before = fake.requests().len();
    for bad in ["..", "a/b", "", "A"] {
        assert!(client(&fake).model_catalog(&Provider::Other(bad.into())).is_err(), "{bad}");
    }
    assert_eq!(fake.requests().len(), before);
}

#[test]
fn codex_quota_goes_through_api_call() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(0);
    let usage = r#"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":40,"limit_window_seconds":18000,"reset_at":1797990000},"secondary_window":{"used_percent":10,"limit_window_seconds":604800,"reset_at":1798500000}}}"#;
    fake.on(
        "POST /v8/management/requests/api-call",
        vec![ok(json!({"status_code": 200, "header": {}, "body": usage}))],
    );
    let q = client(&fake).quota(&account).unwrap();
    assert_eq!(q.source, QuotaSource::Live);
    assert_eq!(q.plan.as_deref(), Some("Pro"));
    assert_eq!(q.windows.iter().map(|w| w.id.as_str()).collect::<Vec<_>>(), ["5h", "week"]);
    let sent = fake.last_json();
    assert_eq!(sent["auth_index"], "a1b2c3");
    assert_eq!(sent["url"], "https://chatgpt.com/backend-api/wham/usage");
    assert_eq!(sent["header"]["Authorization"], "Bearer $TOKEN$");
    assert_eq!(sent["header"]["ChatGPT-Account-Id"], "acct-123");
}

#[test]
fn claude_quota_uses_plan_metadata() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(1);
    let usage = r#"{"five_hour":{"utilization":23,"resets_at":"2026-12-17T14:00:00.000000+00:00"},"seven_day":{"utilization":73}}"#;
    fake.on("POST /v8/management/requests/api-call", vec![ok(json!({"status_code": 200, "body": usage}))]);
    let q = client(&fake).quota(&account).unwrap();
    assert_eq!(q.plan.as_deref(), Some("Max 20x"));
    assert_eq!(q.windows.len(), 2);
    assert_eq!(fake.last_json()["url"], "https://api.anthropic.com/api/oauth/usage");
}

#[test]
fn antigravity_falls_back_to_model_quotas() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(2);
    let models = r#"{"models":{"gemini-4-neon":{"modelProvider":"MODEL_PROVIDER_GOOGLE","quotaInfo":{"remainingFraction":0.25,"resetTime":"2026-12-17T15:00:00Z"}}}}"#;
    fake.on(
        "POST /v8/management/requests/api-call",
        vec![ok(json!({"status_code": 500, "body": "{}"})), ok(json!({"status_code": 200, "body": models}))],
    );
    let q = client(&fake).quota(&account).unwrap();
    assert_eq!(q.windows[0].id, "quota");
    assert_eq!(q.windows[0].percent, 75.0);
    let urls: Vec<Value> = fake
        .requests()
        .iter()
        .filter_map(|r| r.body.as_deref().and_then(|b| serde_json::from_slice::<Value>(b).ok()))
        .map(|j| j["url"].clone())
        .collect();
    assert_eq!(
        urls,
        [
            "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
            "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels"
        ]
    );
    assert!(fake.last_json()["data"].as_str().unwrap().contains("proj-42"));
}

#[test]
fn upstream_rejection_ends_the_read_without_observed_values() {
    let fake = Fake::default();
    let list = accounts(&fake);
    fake.on("POST /v8/management/requests/api-call", vec![ok(json!({"status_code": 401, "body": "{}"}))]);
    assert_eq!(client(&fake).quota(&list[1]).unwrap_err(), CliProxyError::AccountUnauthorized);
    assert_eq!(client(&fake).quota(&list[3]).unwrap_err(), CliProxyError::QuotaUnsupported);

    // Antigravity has a second route; a rejected token is not tried on it.
    let antigravity = Fake::default();
    antigravity.on("POST /v8/management/requests/api-call", vec![ok(json!({"status_code": 403, "body": "{}"}))]);
    assert_eq!(client(&antigravity).quota(&list[2]).unwrap_err(), CliProxyError::AccountUnauthorized);
    assert_eq!(antigravity.requests().len(), 1);

    // The proxy failing the call is a plain failure; the app decides about observed values.
    let other = Fake::default();
    other.on("POST /v8/management/requests/api-call", vec![status(400, json!({"error": "auth token not found"}))]);
    assert!(matches!(client(&other).quota(&list[1]).unwrap_err(), CliProxyError::Http(400, _)));

    let codex = observed_quota(&list[0]).unwrap();
    assert_eq!(codex.plan.as_deref(), Some("Pro"));
    assert_eq!(codex.windows[0].resets_at, Some(list[0].quota_observed_at.unwrap() + 600_000));
    assert_eq!(codex.windows[1].resets_at, Some(1_798_000_000_000));
    assert!(observed_quota(&list[2]).is_none());
}

#[test]
fn ip_ban_holds_for_every_key_and_lifts_on_time() {
    let fake = Fake::default();
    let msg = "IP banned due to too many failed attempts. Try again in 1m30s";
    fake.on("GET /v8/management/credentials", vec![status(403, json!({ "error": msg })), ok(json!({"files": []}))]);
    let start = std::time::Instant::now();
    let offset = Arc::new(Mutex::new(std::time::Duration::ZERO));
    let clock = offset.clone();
    let c = Client::with_clock(
        Endpoint::default(),
        fake.clone(),
        MemorySecretStore::with_key("right", Endpoint::default()),
        move || start + *clock.lock().unwrap(),
    );
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Locked(msg.into()));
    assert!(c.is_locked());
    // A new key does not lift an IP ban.
    c.store_management_key("another", &action()).unwrap();
    *offset.lock().unwrap() = std::time::Duration::from_secs(90);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Locked(msg.into()));
    assert_eq!(fake.requests().len(), 1);

    *offset.lock().unwrap() = std::time::Duration::from_secs(92);
    assert!(!c.is_locked());
    assert!(c.accounts().unwrap().is_empty());
    assert_eq!(fake.requests().len(), 2);
    assert_eq!(fake.last().header("Authorization"), Some("Bearer another"));
}

#[test]
fn refusal_is_not_a_ban_or_a_rejection() {
    let fake = Fake::default();
    fake.on("GET /v8/management/credentials", vec![status(403, json!({"error": "remote management disabled"}))]);
    fake.on("GET /v8/management/server/server-id", vec![ok(json!({"server-id": "x"}))]);
    let c = client(&fake);
    assert_eq!(c.accounts().unwrap_err(), CliProxyError::Forbidden("remote management disabled".into()));
    assert!(!c.is_locked());
    c.server_info().unwrap();
    assert_eq!(fake.requests().len(), 2);
}

#[test]
fn concurrent_calls_with_a_rejected_key_cost_one_attempt() {
    let fake = Fake::default();
    fake.on("GET /v8/management/credentials", vec![status(401, json!({"error": "invalid management key"}))]);
    let c = Arc::new(client(&fake));
    let threads: Vec<_> = (0..6)
        .map(|_| {
            let c = c.clone();
            std::thread::spawn(move || c.accounts().unwrap_err())
        })
        .collect();
    for thread in threads {
        assert_eq!(thread.join().unwrap(), CliProxyError::Unauthorized);
    }
    assert_eq!(fake.requests().len(), 1);
}

#[test]
fn login_opens_only_provider_sign_in_pages() {
    let fake = Fake::default();
    fake.on(
        "POST /v8/management/oauth/auth-url",
        vec![
            ok(json!({"status": "ok", "url": "https://auth.openai.com/oauth/authorize?state=s1", "state": "s1-AbC_9"})),
            ok(json!({"status": "ok", "url": "https://evil.example/login", "state": "s2"})),
            ok(json!({"status": "ok", "url": "http://auth.openai.com/oauth/authorize", "state": "s3"})),
        ],
    );
    let c = client(&fake);
    let s = c.start_login(&Provider::Codex, None, &action()).unwrap();
    assert_eq!(s.state, "s1-AbC_9");
    assert_eq!(fake.last_json(), json!({"provider": "codex", "is_webui": true}));
    assert_eq!(c.start_login(&Provider::Codex, None, &action()).unwrap_err(), CliProxyError::UntrustedLoginUrl);
    assert_eq!(c.start_login(&Provider::Codex, None, &action()).unwrap_err(), CliProxyError::UntrustedLoginUrl);
    assert!(c.start_login(&Provider::Other("kimi".into()), None, &action()).is_err());
}

#[test]
fn login_status_and_cancel() {
    let fake = Fake::default();
    fake.on(
        "GET /v8/management/oauth/status",
        vec![
            ok(json!({"status": "wait"})),
            ok(json!({"status": "ok", "auth_id": "codex-new.json"})),
            ok(json!({"status": "error", "error": "Authentication failed\n"})),
        ],
    );
    let c = client(&fake);
    assert_eq!(c.login_status("abc").unwrap(), LoginStatus::Waiting);
    assert_eq!(c.login_status("abc").unwrap(), LoginStatus::Completed { auth_id: Some("codex-new.json".into()) });
    assert_eq!(c.login_status("abc").unwrap(), LoginStatus::Failed("Authentication failed".into()));
    assert!(c.login_status("a b&x=1").is_err());
    assert_eq!(fake.requests().len(), 3);
    fake.on("DELETE /v8/management/oauth/session", vec![ok(json!({"status": "ok"}))]);
    c.cancel_login("abc", &action()).unwrap();
    assert_eq!(path_and_query(&fake.last().url).1.as_deref(), Some("state=abc"));
}

#[test]
fn account_writes_send_only_what_they_need() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(0);
    let c = client(&fake);
    fake.on("PATCH /v8/management/credentials/status", vec![ok(json!({"status": "ok"}))]);
    c.set_disabled(true, &account, &action()).unwrap();
    assert_eq!(fake.last_json(), json!({"name": account.name, "disabled": true, "auth_index": "a1b2c3"}));

    fake.on("DELETE /v8/management/credentials", vec![ok(json!({"status": "ok"}))]);
    c.delete(&account, &action()).unwrap();
    assert_eq!(path_and_query(&fake.last().url).1.as_deref(), Some("name=codex-dev%40example.com-pro.json"));

    fake.on("PATCH /v8/management/credentials/fields", vec![ok(json!({"status": "ok"}))]);
    c.set_routing(Some(1), Some(5), &account, &action()).unwrap();
    assert_eq!(fake.last_json(), json!({"name": account.name, "priority": 1, "weight": 5}));
    assert!(c.set_routing(None, Some(2_000_000), &account, &action()).is_err());

    fake.on("POST /v8/management/routing/cooldown/reset", vec![ok(json!({"status": "ok"}))]);
    c.reset_cooldown(&account, &action()).unwrap();
    assert_eq!(fake.last_json(), json!({"auth_index": "a1b2c3"}));

    let wildcard = Account { name: "*".into(), ..account };
    let before = fake.requests().len();
    assert!(c.delete(&wildcard, &action()).is_err());
    assert_eq!(fake.requests().len(), before);
}

#[test]
fn routing_read_and_guarded_writes() {
    let fake = Fake::default();
    fake.on(
        "GET /v8/management/config/routing",
        vec![Reply {
            status: 200,
            headers: vec![("ETag", "\"sha-1\"")],
            body: json!({"strategy": "ff", "session-affinity": true, "session-affinity-ttl": "30m"}),
        }],
    );
    let c = client(&fake);
    let r = c.routing().unwrap();
    assert_eq!(r.strategy, Some(RoutingStrategy::FillFirst));
    assert!(r.session_affinity);
    assert_eq!(r.session_affinity_ttl.as_deref(), Some("30m"));
    assert_eq!(r.etag.as_deref(), Some("\"sha-1\""));

    fake.on(
        "PUT /v8/management/config/routing/strategy",
        vec![
            Reply { status: 200, headers: vec![("ETag", "\"sha-2\"")], body: json!({"status": "ok"}) },
            status(412, json!({"error": "precondition_failed"})),
        ],
    );
    let etag = c.set_strategy(RoutingStrategy::WeightedRoundRobin, r.etag.as_deref(), &action()).unwrap();
    assert_eq!(etag.as_deref(), Some("\"sha-2\""));
    let put = fake.last();
    assert_eq!(put.header("If-Match"), Some("\"sha-1\""));
    assert_eq!(put.body.as_deref(), Some(&b"\"weighted-round-robin\""[..]));
    assert_eq!(
        c.set_strategy(RoutingStrategy::FillFirst, r.etag.as_deref(), &action()).unwrap_err(),
        CliProxyError::Conflict
    );

    fake.on("PUT /v8/management/config/routing/session-affinity", vec![ok(json!({"status": "ok"}))]);
    c.set_session_affinity(false, None, &action()).unwrap();
    assert_eq!(fake.last().body.as_deref(), Some(&b"false"[..]));
    fake.on("PUT /v8/management/config/routing/session-affinity-ttl", vec![ok(json!({"status": "ok"}))]);
    c.set_session_affinity_ttl("2h30m", None, &action()).unwrap();
    assert!(c.set_session_affinity_ttl("1 day", None, &action()).is_err());

    let missing = Fake::default();
    missing.on("GET /v8/management/config/routing", vec![status(404, json!({"error": "not_found"}))]);
    let d = client(&missing).routing().unwrap();
    assert_eq!((d.strategy, d.session_affinity, d.etag), (Some(RoutingStrategy::RoundRobin), false, None));
}

#[test]
fn affinity_release() {
    let fake = Fake::default();
    let account = accounts(&fake).remove(0);
    fake.on(
        "DELETE /v8/management/routing/session-affinity",
        vec![ok(json!({"status": "ok", "auth_index": "a1b2c3", "removed": 3, "active": true}))],
    );
    let c = client(&fake);
    assert_eq!(c.release_affinity_of(&account, &action()).unwrap(), AffinityRelease { removed: 3, active: true });
    assert_eq!(path_and_query(&fake.last().url).1.as_deref(), Some("auth_index=a1b2c3"));
    c.release_affinity_session("sess-1", &action()).unwrap();
    assert_eq!(path_and_query(&fake.last().url).1.as_deref(), Some("session_id=sess-1"));
}

#[test]
fn strategy_aliases_match_proxy() {
    assert_eq!(RoutingStrategy::normalize(""), Some(RoutingStrategy::RoundRobin));
    assert_eq!(RoutingStrategy::normalize("RR"), Some(RoutingStrategy::RoundRobin));
    assert_eq!(RoutingStrategy::normalize("wrr"), Some(RoutingStrategy::WeightedRoundRobin));
    assert_eq!(RoutingStrategy::normalize("fillfirst"), Some(RoutingStrategy::FillFirst));
    assert_eq!(RoutingStrategy::normalize("random"), None);
}
