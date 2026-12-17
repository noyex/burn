//! Per-account limits for proxy credentials. Mirrors `CLIProxyQuota.swift`.
//!
//! Live reads go through the proxy's `requests/api-call`: Burn names the account by `auth_index`
//! and writes `$TOKEN$` where the token belongs; the proxy fills it in and calls the provider.
//! The token never reaches Burn, and only the fixed URLs below are requested.

use super::model::{Account, Provider, Quota, QuotaSource};
use crate::limits::http::json_f64;
use crate::limits::{antigravity, claude, codex};
use crate::model::LimitWindow;
use serde_json::{Value, json};

pub const CLAUDE_USAGE_URL: &str = "https://api.anthropic.com/api/oauth/usage";
pub const CODEX_USAGE_URL: &str = "https://chatgpt.com/backend-api/wham/usage";
pub const ANTIGRAVITY_SUMMARY_URL: &str = "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary";
pub const ANTIGRAVITY_MODELS_URL: &str = "https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels";

const ANTIGRAVITY_USER_AGENT: &str = "antigravity/hub/2.24.0 (aidev_client; os_type=windows; arch=x64; cl=963137146)";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UpstreamCall {
    pub method: &'static str,
    pub url: &'static str,
    pub headers: Vec<(&'static str, String)>,
    pub body: Option<String>,
}

/// Upstream calls for one account, tried in order until one yields windows.
pub fn quota_calls(account: &Account) -> Vec<UpstreamCall> {
    let bearer = || ("Authorization", "Bearer $TOKEN$".to_string());
    match account.provider {
        Provider::Claude => vec![UpstreamCall {
            method: "GET",
            url: CLAUDE_USAGE_URL,
            headers: vec![bearer(), ("anthropic-beta", "oauth-2025-04-20".into())],
            body: None,
        }],
        Provider::Codex => {
            let mut headers = vec![bearer(), ("User-Agent", "codex_cli_rs".into())];
            if let Some(id) = &account.chatgpt_account_id {
                headers.push(("ChatGPT-Account-Id", id.clone()));
            }
            vec![UpstreamCall { method: "GET", url: CODEX_USAGE_URL, headers, body: None }]
        }
        Provider::Antigravity => {
            let body = match &account.project_id {
                Some(p) => json!({ "project": p }).to_string(),
                None => "{}".into(),
            };
            let headers = vec![
                bearer(),
                ("Content-Type", "application/json".into()),
                ("User-Agent", ANTIGRAVITY_USER_AGENT.into()),
            ];
            [ANTIGRAVITY_SUMMARY_URL, ANTIGRAVITY_MODELS_URL]
                .into_iter()
                .map(|url| UpstreamCall { method: "POST", url, headers: headers.clone(), body: Some(body.clone()) })
                .collect()
        }
        Provider::Other(_) => Vec::new(),
    }
}

/// Parses a provider response body (already unwrapped from `api-call`).
pub(crate) fn parse_live(json: &Value, account: &Account, call: &UpstreamCall, requested_at: i64) -> Option<Quota> {
    let (plan, windows) = match account.provider {
        Provider::Claude => {
            let limits = claude::parse_claude(json, &Value::Null, requested_at).ok()?;
            (claude_plan(account), limits.windows)
        }
        Provider::Codex => {
            let mut limits = codex::parse_codex_usage(json, requested_at).ok()?;
            if limits.plan.is_none() {
                limits.plan = codex::plan(account.codex_plan.as_deref());
            }
            (limits.plan, limits.windows)
        }
        Provider::Antigravity if call.url == ANTIGRAVITY_SUMMARY_URL => {
            (None, antigravity::parse_summary(json, requested_at))
        }
        Provider::Antigravity => (None, antigravity::parse_models(json)),
        Provider::Other(_) => return None,
    };
    (!windows.is_empty()).then_some(Quota { plan, windows, source: QuotaSource::Live, fetched_at: requested_at })
}

/// `organization_type` is e.g. `claude_max`, `rate_limit_tier` e.g. `default_claude_max_20x`.
pub(crate) fn claude_plan(account: &Account) -> Option<String> {
    let tier = account.claude_rate_limit_tier.as_deref().unwrap_or("").to_lowercase();
    let org = account.claude_organization_type.as_deref().unwrap_or("").to_lowercase();
    if tier.contains("20x") {
        return Some("Max 20x".into());
    }
    if tier.contains("5x") {
        return Some("Max 5x".into());
    }
    [("max", "Max"), ("pro", "Pro"), ("team", "Team"), ("enterprise", "Enterprise")]
        .into_iter()
        .find(|(needle, _)| org.contains(needle) || tier.contains(needle))
        .map(|(_, plan)| plan.to_string())
}

/// Limits from the rate-limit headers the proxy recorded on its last request with this account
/// (`quota.signals` in the credential list). No request is made. Claude and Codex only.
pub fn observed_quota(account: &Account) -> Option<Quota> {
    let s = &account.quota_signals;
    let observed_at = account.quota_observed_at?;
    let num = |k: &str| s.get(k).and_then(|v| v.trim().parse::<f64>().ok());
    let mut windows = Vec::new();
    let plan = match account.provider {
        Provider::Claude => {
            for (key, id, label) in [("5h", "5h", "5h"), ("7d", "week", "Week")] {
                let Some(used) = num(&format!("anthropic-ratelimit-unified-{key}-utilization")) else { continue };
                windows.push(LimitWindow {
                    id: id.into(),
                    label: label.into(),
                    percent: used * 100.0,
                    resets_at: num(&format!("anthropic-ratelimit-unified-{key}-reset")).map(|s| (s * 1000.0) as i64),
                    minor: false,
                });
            }
            claude_plan(account)
        }
        Provider::Codex => {
            for slot in ["primary", "secondary"] {
                let Some(used) = num(&format!("x-codex-{slot}-used-percent")) else { continue };
                let minutes = num(&format!("x-codex-{slot}-window-minutes")).unwrap_or(0.0);
                let (id, label) = codex::window_name(minutes * 60.0);
                let resets_at = num(&format!("x-codex-{slot}-reset-at")).map(|s| (s * 1000.0) as i64).or_else(|| {
                    num(&format!("x-codex-{slot}-reset-after-seconds")).map(|a| observed_at + (a * 1000.0) as i64)
                });
                windows.push(LimitWindow { id, label, percent: used, resets_at, minor: false });
            }
            windows.sort_by_key(|w| w.resets_at.unwrap_or(i64::MAX));
            codex::plan(s.get("x-codex-plan-type").map(String::as_str).or(account.codex_plan.as_deref()))
        }
        Provider::Antigravity | Provider::Other(_) => return None,
    };
    (!windows.is_empty()).then_some(Quota { plan, windows, source: QuotaSource::Observed, fetched_at: observed_at })
}

/// `status_code` of an `api-call` reply.
pub(crate) fn upstream_status(wrapper: &Value) -> u16 {
    json_f64(wrapper.get("status_code")).map(|v| v as u16).unwrap_or(0)
}
