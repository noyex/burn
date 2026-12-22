//! Port of `CursorUsage.swift` and T3 Code's Cursor account usage reader.
//! Fetches billed token events from Cursor's DashboardService API and also decodes T3's local
//! `usage-cursor-account-cache-v2.json` as an offline / T3-only fallback.

use crate::limits::http;
use crate::parsers::{Speed, TokenTotals, UsageRecord};
use crate::paths::Paths;
use rusqlite::{Connection, OpenFlags};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::env;
use std::fs;
use std::path::Path;
use std::time::Duration;

pub const BASE_URL: &str = "https://api2.cursor.sh";
/// Overlap window re-fetched on incremental syncs (1 hour, matching T3's `KR = 36e5`).
pub const OVERLAP_MS: i64 = 3_600_000;
/// Minimum interval between live API syncs for the same account (60 seconds, matching T3).
pub const MIN_REFRESH_INTERVAL_MS: i64 = 60_000;
const PAGE_SIZE: usize = 1000;

#[derive(Debug, PartialEq, Eq)]
pub enum FetchError {
    InvalidAuth,
    TokenExpired,
    Http(u16),
    Network(String),
    BadResponse(String),
}

#[derive(Clone, Debug)]
pub struct AccountBatch {
    pub account_key: String,
    pub records: Vec<UsageRecord>,
}

// MARK: - Credentials

fn env_non_empty(name: &str) -> Option<String> {
    let v = env::var(name).ok()?;
    let trimmed = v.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

fn keychain_token() -> Option<String> {
    #[cfg(target_os = "macos")]
    {
        http::keychain_password("cursor-access-token", Some("cursor-user"))
    }
    #[cfg(not(target_os = "macos"))]
    {
        None
    }
}

pub fn has_local_credentials(paths: &Paths) -> bool {
    if paths.use_system_credentials() {
        if env_non_empty("CURSOR_AUTH_TOKEN").is_some() || env_non_empty("CURSOR_API_KEY").is_some() {
            return true;
        }
        #[cfg(target_os = "macos")]
        if http::keychain_item_exists("cursor-access-token", Some("cursor-user")) {
            return true;
        }
    }
    item_value(&paths.cursor_state_db(), "cursorAuth/accessToken").is_some()
}

pub fn resolve_access_token(paths: &Paths) -> Option<String> {
    if paths.use_system_credentials() {
        if let Some(t) = env_non_empty("CURSOR_AUTH_TOKEN") {
            return Some(t);
        }
        if let Some(t) = keychain_token() {
            return Some(t);
        }
    }
    if let Some(t) = item_value(&paths.cursor_state_db(), "cursorAuth/accessToken") {
        return Some(t);
    }
    if paths.use_system_credentials()
        && let Some(key) = env_non_empty("CURSOR_API_KEY")
    {
        return exchange_api_key(&key).ok();
    }
    None
}

/// Exchanges a Cursor API key for a short-lived Bearer access token (mirrors T3's `exchangeCursorApiKey`).
pub fn exchange_api_key(api_key: &str) -> Result<String, FetchError> {
    let bearer = format!("Bearer {api_key}");
    let (status, body) =
        http::post_json(&format!("{BASE_URL}/auth/exchange_user_api_key"), &[("Authorization", &bearer)], "{}")
            .map_err(|e| FetchError::Network(e.to_string()))?;
    if status == 401 || status == 403 {
        return Err(FetchError::TokenExpired);
    }
    if !(200..300).contains(&status) {
        return Err(FetchError::Http(status));
    }
    let json = http::parse_json_object(&body).map_err(|_| FetchError::BadResponse("Invalid JSON".into()))?;
    json.get("accessToken")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .ok_or_else(|| FetchError::BadResponse("Missing accessToken".into()))
}

/// One ItemTable value from Cursor's state DB, opened read-only (Cursor may have it open).
pub fn item_value(db_path: &Path, key: &str) -> Option<String> {
    if !db_path.is_file() {
        return None;
    }
    let conn = Connection::open_with_flags(db_path, OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX)
        .ok()?;
    conn.busy_timeout(Duration::from_secs(1)).ok()?;
    let raw: Vec<u8> = conn
        .query_row("SELECT value FROM ItemTable WHERE key = ?1", [key], |r| match r.get_ref(0)? {
            rusqlite::types::ValueRef::Text(t) | rusqlite::types::ValueRef::Blob(t) => Ok(t.to_vec()),
            _ => Ok(Vec::new()),
        })
        .ok()?;
    let s = String::from_utf8_lossy(&raw);
    let v = s.trim_matches(|c: char| c.is_whitespace() || c == '"');
    (!v.is_empty()).then(|| v.to_string())
}

// MARK: - Model & Identity

/// Maps a Cursor model slug to its LiteLLM pricing key (mirrors T3's `cursorRateModel`).
pub fn rate_model(model: &str) -> String {
    let mut s = model.strip_prefix("cursor-").unwrap_or(model);
    // Strip `(?:-thinking)?(?:-(?:none|minimal|low|medium|high|xhigh|max))?(?:-fast)?$` from right to left.
    if let Some(rest) = s.strip_suffix("-fast") {
        s = rest;
    }
    for effort in ["-none", "-minimal", "-low", "-medium", "-high", "-xhigh", "-max"] {
        if let Some(rest) = s.strip_suffix(effort) {
            s = rest;
            break;
        }
    }
    if let Some(rest) = s.strip_suffix("-thinking") {
        s = rest;
    }
    if s.starts_with("grok-") { format!("xai/{s}") } else { s.to_string() }
}

pub fn sha256_hex(text: &str) -> String {
    let digest = Sha256::digest(text.as_bytes());
    crate::util::hex(&digest)
}

/// Decodes a JWT payload's `sub` claim locally and hashes it identically to T3's `accountKey`.
pub fn account_key_from_jwt(token: &str) -> Option<String> {
    let payload_b64 = token.split('.').nth(1)?;
    let bytes = decode_base64url(payload_b64)?;
    let val: Value = serde_json::from_slice(&bytes).ok()?;
    let sub = val.get("sub").and_then(Value::as_str).filter(|s| !s.is_empty())?;
    Some(sha256_hex(sub))
}

fn decode_base64url(input: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(input.len() * 3 / 4);
    let mut buf: u32 = 0;
    let mut bits: u8 = 0;
    for b in input.bytes() {
        if b == b'=' {
            break;
        }
        let val: u32 = match b {
            b'A'..=b'Z' => u32::from(b - b'A'),
            b'a'..=b'z' => u32::from(b - b'a') + 26,
            b'0'..=b'9' => u32::from(b - b'0') + 52,
            b'-' | b'+' => 62,
            b'_' | b'/' => 63,
            _ => return None,
        };
        buf = (buf << 6) | val;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 0xff) as u8);
        }
    }
    Some(out)
}

/// Serializes a billed event's identity in the exact order and format as V8's `JSON.stringify` in T3.
pub fn billed_event_identity(
    team_id: Option<i64>,
    ts_ms: i64,
    model: &str,
    session_id: &str,
    totals: TokenTotals,
    reported_cost: Option<f64>,
) -> String {
    let mut parts = Vec::with_capacity(6);
    if let Some(tid) = team_id {
        parts.push(tid.to_string());
    }
    parts.push(ts_ms.to_string());
    parts.push(json_string(model));
    parts.push(json_string(session_id));
    parts.push(format!(
        "{{\"uncachedInputTokens\":{},\"cachedInputTokens\":{},\"cacheCreationTokens\":{},\"outputTokens\":{},\"reasoningTokens\":{}}}",
        totals.uncached, totals.cached, totals.cache_creation, totals.output, totals.reasoning
    ));
    parts.push(json_nullable_number(reported_cost));
    format!("[{}]", parts.join(","))
}

/// KMP longest suffix of `prev` that matches a prefix of `curr` (mirrors T3's `boundaryOverlap`).
pub fn boundary_overlap(prev: &[String], curr: &[String]) -> usize {
    if prev.is_empty() || curr.is_empty() {
        return 0;
    }
    let sep = String::new();
    let mut combined: Vec<&str> = Vec::with_capacity(curr.len() + 1 + prev.len());
    combined.extend(curr.iter().map(String::as_str));
    combined.push(&sep);
    combined.extend(prev.iter().map(String::as_str));
    let mut pi = vec![0usize; combined.len()];
    for i in 1..combined.len() {
        let mut j = pi[i - 1];
        while j > 0 && combined[i] != combined[j] {
            j = pi[j - 1];
        }
        if combined[i] == combined[j] {
            j += 1;
        }
        pi[i] = j;
    }
    *pi.last().unwrap_or(&0)
}

pub fn canonical_json(v: &Value) -> String {
    match v {
        Value::Null => "null".into(),
        Value::Bool(b) => if *b { "true" } else { "false" }.into(),
        Value::Number(n) => n.as_f64().map(|d| json_nullable_number(Some(d))).unwrap_or_else(|| n.to_string()),
        Value::String(s) => json_string(s),
        Value::Array(arr) => format!("[{}]", arr.iter().map(canonical_json).collect::<Vec<_>>().join(",")),
        Value::Object(map) => {
            let sorted: BTreeMap<&String, &Value> = map.iter().collect();
            let body = sorted
                .into_iter()
                .map(|(k, v)| format!("{}:{}", json_string(k), canonical_json(v)))
                .collect::<Vec<_>>()
                .join(",");
            format!("{{{body}}}")
        }
    }
}

// MARK: - Live API fetch

pub fn fetch_account_usage(token: &str, since_ms: i64, until_ms: i64) -> Result<AccountBatch, FetchError> {
    if since_ms < 0 || since_ms > until_ms {
        return Err(FetchError::BadResponse("Invalid date window".into()));
    }

    let me = dashboard_post("GetMe", token, "{}")?;
    let teams = dashboard_post("GetTeams", token, "{}")?;

    let user_id =
        positive_i64(me.get("userId")).ok_or_else(|| FetchError::BadResponse("Invalid account user".into()))?;
    let account_key = account_key_from_jwt(token)
        .or_else(|| me.get("authId").and_then(Value::as_str).filter(|s| !s.is_empty()).map(sha256_hex))
        .ok_or(FetchError::InvalidAuth)?;

    let mut team_ids = Vec::new();
    let mut seen_teams = HashSet::new();
    if let Some(arr) = teams.get("teams").and_then(Value::as_array) {
        for item in arr {
            let tid =
                positive_i64(item.get("id")).ok_or_else(|| FetchError::BadResponse("Invalid account teams".into()))?;
            if seen_teams.insert(tid) {
                team_ids.push(tid);
            }
        }
    }

    let mut scopes: Vec<Option<i64>> = Vec::with_capacity(1 + team_ids.len());
    scopes.push(None);
    scopes.extend(team_ids.into_iter().map(Some));

    let mut all_records = Vec::new();
    for team_id in scopes {
        let records = fetch_scope(token, &account_key, team_id, user_id, since_ms, until_ms)?;
        all_records.extend(records);
    }
    Ok(AccountBatch { account_key, records: all_records })
}

fn fetch_scope(
    token: &str,
    account_key: &str,
    team_id: Option<i64>,
    user_id: i64,
    since_ms: i64,
    until_ms: i64,
) -> Result<Vec<UsageRecord>, FetchError> {
    let mut pages: Vec<Vec<Value>> = Vec::new();
    let mut expected_total: Option<usize> = None;
    let mut page: usize = 1;

    loop {
        let max_pages = expected_total.map(|t| t.div_ceil(PAGE_SIZE) * 2 + 1).unwrap_or(1000);
        if page > max_pages {
            return Err(FetchError::BadResponse("Account usage page limit exceeded".into()));
        }

        let body = if let Some(tid) = team_id {
            json!({
                "page": page,
                "pageSize": PAGE_SIZE,
                "startDate": since_ms.to_string(),
                "endDate": until_ms.to_string(),
                "teamId": tid,
                "userId": user_id,
            })
        } else {
            json!({
                "page": page,
                "pageSize": PAGE_SIZE,
                "startDate": since_ms.to_string(),
                "endDate": until_ms.to_string(),
            })
        };

        let resp = dashboard_post("GetFilteredUsageEvents", token, &body.to_string())?;
        let obj = resp.as_object().ok_or_else(|| FetchError::BadResponse("Invalid account usage page".into()))?;
        let count_val = if obj.is_empty() { Some(json!(0)) } else { obj.get("totalUsageEventsCount").cloned() };
        let empty_events = obj.is_empty() || (obj.len() == 1 && obj.contains_key("totalUsageEventsCount"));

        if let Some(cv) = count_val.as_ref().filter(|v| !v.is_null()) {
            let count = non_negative_usize(Some(cv))
                .ok_or_else(|| FetchError::BadResponse("Inconsistent account usage total".into()))?;
            if expected_total.is_some_and(|prev| prev != count) {
                return Err(FetchError::BadResponse("Inconsistent account usage total".into()));
            }
            expected_total = Some(count);
        }

        let events: Vec<Value> = if empty_events {
            Vec::new()
        } else {
            let arr = obj
                .get("usageEventsDisplay")
                .and_then(Value::as_array)
                .ok_or_else(|| FetchError::BadResponse("Inconsistent account usage page".into()))?;
            if arr.len() > PAGE_SIZE {
                return Err(FetchError::BadResponse("Inconsistent account usage page".into()));
            }
            arr.clone()
        };

        let count = events.len();
        pages.push(events);
        if count < PAGE_SIZE {
            break;
        }
        page += 1;
    }

    parse_scope_pages(&pages, expected_total, account_key, team_id, since_ms, until_ms)
}

/// Parses paginated `GetFilteredUsageEvents` responses for one scope, resolving page-boundary overlaps
/// and assigning deterministic T3-compatible `dedupe_key`s.
pub fn parse_scope_pages(
    pages: &[Vec<Value>],
    total_count: Option<usize>,
    account_key: &str,
    team_id: Option<i64>,
    since_ms: i64,
    until_ms: i64,
) -> Result<Vec<UsageRecord>, FetchError> {
    struct Slice {
        start: usize,
        end: usize,
        overlap: usize,
    }

    let mut parsed: Vec<Option<UsageRecord>> = Vec::new();
    let mut slices: Vec<Slice> = Vec::new();
    let mut prev_events: &[Value] = &[];
    let mut prev_canonical: Vec<String> = Vec::new();

    for events in pages {
        let start = parsed.len();
        let curr_canonical: Vec<String> = events.iter().map(canonical_json).collect();
        let overlap = if prev_events.is_empty() || events.is_empty() {
            0
        } else {
            let first_ts = events[0].get("timestamp");
            let needs_check = match first_ts {
                Some(Value::String(s)) => {
                    prev_events.iter().any(|e| e.get("timestamp").and_then(Value::as_str) == Some(s.as_str()))
                }
                Some(Value::Number(n)) => {
                    prev_events.iter().any(|e| e.get("timestamp").and_then(Value::as_f64) == n.as_f64())
                }
                _ => true,
            };
            if needs_check { boundary_overlap(&prev_canonical, &curr_canonical) } else { 0 }
        };
        prev_events = events;
        prev_canonical = curr_canonical;

        for ev in events {
            let Some(tu_raw) = ev.get("tokenUsage").filter(|v| !v.is_null()) else {
                parsed.push(None);
                continue;
            };
            let tu = tu_raw.as_object();
            for key in ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens", "totalCents"] {
                if let Some(v) = tu.and_then(|m| m.get(key)).filter(|v| !v.is_null()) {
                    let ok = v.as_f64().is_some_and(|d| d.is_finite() && d >= 0.0);
                    if !ok {
                        return Err(FetchError::BadResponse("Invalid account usage totals".into()));
                    }
                }
            }
            let Some(ts_f64) = parse_timestamp_f64(ev.get("timestamp")).filter(|d| d.abs() <= 1e15) else {
                return Err(FetchError::BadResponse("Invalid account usage event".into()));
            };
            let Some(model) = ev.get("model").and_then(Value::as_str).filter(|s| !s.is_empty()) else {
                return Err(FetchError::BadResponse("Invalid account usage event".into()));
            };
            let ts_ms = ts_f64 as i64;
            if ts_ms < since_ms || ts_ms > until_ms {
                parsed.push(None);
                continue;
            }
            let totals = TokenTotals {
                uncached: positive_trunc_i64(tu.and_then(|m| m.get("inputTokens"))),
                cached: positive_trunc_i64(tu.and_then(|m| m.get("cacheReadTokens"))),
                cache_creation: positive_trunc_i64(tu.and_then(|m| m.get("cacheWriteTokens"))),
                cache_creation_1h: 0,
                output: positive_trunc_i64(tu.and_then(|m| m.get("outputTokens"))),
                reasoning: 0,
            };
            let reported_cost = tu.and_then(|m| m.get("totalCents")).and_then(Value::as_f64).map(|c| c / 100.0);
            let session_id = ev.get("conversationId").and_then(Value::as_str).unwrap_or("").to_string();
            let ident_hash =
                sha256_hex(&billed_event_identity(team_id, ts_ms, model, &session_id, totals, reported_cost));

            parsed.push(Some(UsageRecord {
                provider: "cursor".into(),
                ts_ms,
                model: model.to_string(),
                rate_model: Some(rate_model(model)),
                session_id,
                project: None,
                totals,
                reported_cost,
                speed: Speed::Standard,
                dedupe_key: Some(ident_hash),
                tier_turn: None,
            }));
        }
        slices.push(Slice { start, end: parsed.len(), overlap });
    }

    let total_seen = parsed.len();
    if let Some(total) = total_count
        && total_seen < total
    {
        return Err(FetchError::BadResponse("Incomplete account usage pages".into()));
    }
    let mut extra = total_count.map(|t| total_seen - t).unwrap_or(0);
    let mut occurrences: HashMap<String, usize> = HashMap::new();
    let mut records = Vec::new();

    for slice in slices {
        let skip = extra.min(slice.overlap);
        extra -= skip;
        for item in &mut parsed[slice.start + skip..slice.end] {
            let Some(mut r) = item.take() else { continue };
            let Some(ident_hash) = r.dedupe_key.take() else { continue };
            let occ = *occurrences.get(&ident_hash).unwrap_or(&0);
            occurrences.insert(ident_hash.clone(), occ + 1);
            r.dedupe_key = Some(format!("cursor-account:{account_key}:{ident_hash}:{occ}"));
            records.push(r);
        }
    }
    if extra != 0 {
        return Err(FetchError::BadResponse("Inconsistent account usage boundaries".into()));
    }
    Ok(records)
}

fn dashboard_post(method: &str, token: &str, body: &str) -> Result<Value, FetchError> {
    let bearer = format!("Bearer {token}");
    let url = format!("{BASE_URL}/aiserver.v1.DashboardService/{method}");
    let (status, resp_body) =
        http::post_json(&url, &[("Authorization", &bearer), ("Connect-Protocol-Version", "1")], body)
            .map_err(|e| FetchError::Network(e.to_string()))?;
    if status == 401 || status == 403 {
        return Err(FetchError::TokenExpired);
    }
    if !(200..300).contains(&status) {
        return Err(FetchError::Http(status));
    }
    let json =
        http::parse_json_object(&resp_body).map_err(|_| FetchError::BadResponse("Invalid JSON object".into()))?;
    if json.get("code").and_then(Value::as_str) == Some("unauthenticated") {
        return Err(FetchError::TokenExpired);
    }
    if json.get("error").is_some() || json.get("message").is_some() || json.get("code").is_some() {
        return Err(FetchError::BadResponse(format!("Error response from {method}")));
    }
    Ok(json)
}

// MARK: - T3 Cursor account cache v2

/// Decodes T3 Code's `usage-cursor-account-cache-v2.json` (mirrors `decodeCursorAccountCaches`).
pub fn parse_t3_account_cache(path: &Path) -> Result<Vec<AccountBatch>, anyhow::Error> {
    let bytes = fs::read(path)?;
    Ok(parse_t3_account_cache_bytes(&bytes))
}

pub fn parse_t3_account_cache_bytes(bytes: &[u8]) -> Vec<AccountBatch> {
    let Ok(root) = serde_json::from_slice::<Value>(bytes) else { return Vec::new() };
    let Some(obj) = root.as_object() else { return Vec::new() };
    if obj.get("version").and_then(Value::as_f64) != Some(2.0) {
        return Vec::new();
    }
    let Some(strings_raw) = obj.get("strings").and_then(Value::as_array) else { return Vec::new() };
    let Some(strings): Option<Vec<&str>> = strings_raw.iter().map(Value::as_str).collect() else { return Vec::new() };
    let Some(accounts) = obj.get("accounts").and_then(Value::as_object) else { return Vec::new() };

    let mut keys: Vec<&String> = accounts.keys().collect();
    keys.sort();

    let mut out = Vec::new();
    for key in keys {
        let Some(acc) = accounts.get(key).and_then(Value::as_object) else { continue };
        let Some(account_key) = acc.get("accountKey").and_then(Value::as_str).filter(|s| !s.is_empty()) else {
            continue;
        };
        if finite_f64(acc.get("sinceMs")).is_none()
            || finite_f64(acc.get("untilMs")).is_none()
            || finite_f64(acc.get("fetchedAtMs")).is_none()
        {
            continue;
        }
        let Some(raw_records) = acc.get("records").and_then(Value::as_array) else { continue };

        let mut records = Vec::with_capacity(raw_records.len());
        let mut valid = true;
        for entry in raw_records {
            let Some(r) = entry.as_array() else {
                valid = false;
                break;
            };
            if r.len() < 9 {
                valid = false;
                break;
            }
            let (Some(ts), Some(mi), Some(si), Some(uncached), Some(cached), Some(cache_creation), Some(output)) = (
                finite_i64(r.first()),
                non_negative_usize(r.get(1)),
                non_negative_usize(r.get(2)),
                finite_i64(r.get(3)),
                finite_i64(r.get(4)),
                finite_i64(r.get(5)),
                finite_i64(r.get(6)),
            ) else {
                valid = false;
                break;
            };
            if mi >= strings.len() || si >= strings.len() {
                valid = false;
                break;
            }
            let reported_cost = match r.get(7) {
                Some(Value::Null) => None,
                v => match finite_f64(v) {
                    Some(c) => Some(c),
                    None => {
                        valid = false;
                        break;
                    }
                },
            };
            let dedupe_key = match r.get(8) {
                Some(Value::Null) => None,
                Some(Value::String(s)) => Some(s.clone()),
                _ => {
                    valid = false;
                    break;
                }
            };
            let model = strings[mi];
            let session_id = strings[si];
            records.push(UsageRecord {
                provider: "cursor".into(),
                ts_ms: ts,
                model: model.to_string(),
                rate_model: Some(rate_model(model)),
                session_id: session_id.to_string(),
                project: None,
                totals: TokenTotals { uncached, cached, cache_creation, cache_creation_1h: 0, output, reasoning: 0 },
                reported_cost,
                speed: Speed::Standard,
                dedupe_key,
                tier_turn: None,
            });
        }
        if valid {
            out.push(AccountBatch { account_key: account_key.to_string(), records });
        }
    }
    out
}

// MARK: - Helpers

fn finite_f64(v: Option<&Value>) -> Option<f64> {
    let d = v?.as_f64()?;
    d.is_finite().then_some(d)
}

fn finite_i64(v: Option<&Value>) -> Option<i64> {
    let d = finite_f64(v)?;
    (d.abs() <= 1e15).then_some(d as i64)
}

fn positive_i64(v: Option<&Value>) -> Option<i64> {
    let d = finite_f64(v)?;
    (d > 0.0 && d == d.round() && d <= 1e15).then_some(d as i64)
}

fn non_negative_usize(v: Option<&Value>) -> Option<usize> {
    let d = finite_f64(v)?;
    (d >= 0.0 && d == d.round() && d <= 1e15).then_some(d as usize)
}

fn positive_trunc_i64(v: Option<&Value>) -> i64 {
    match finite_f64(v) {
        Some(d) if d > 0.0 && d <= 1e15 => d.trunc() as i64,
        _ => 0,
    }
}

fn parse_timestamp_f64(v: Option<&Value>) -> Option<f64> {
    match v? {
        Value::String(s) => {
            let t = s.trim();
            if t.is_empty() {
                return None;
            }
            let d: f64 = t.parse().ok()?;
            d.is_finite().then_some(d)
        }
        Value::Number(n) => n.as_f64().filter(|d| d.is_finite()),
        _ => None,
    }
}

fn json_string(s: &str) -> String {
    serde_json::to_string(s).unwrap_or_else(|_| "\"\"".into())
}

fn json_nullable_number(v: Option<f64>) -> String {
    match v {
        Some(d) if d.is_finite() => {
            if d.abs() <= 1e15 && d.trunc() == d {
                (d as i64).to_string()
            } else {
                serde_json::to_string(&d).unwrap_or_else(|_| d.to_string())
            }
        }
        _ => "null".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::database::UsageDatabase;
    use crate::importer;
    use crate::model::{Period, ProviderId};
    use crate::rates::ModelRates;
    use chrono::Local;

    #[test]
    fn rate_model_normalization() {
        assert_eq!(rate_model("composer-2.5-fast"), "composer-2.5");
        assert_eq!(rate_model("claude-fable-5-1-thinking-high"), "claude-fable-5-1");
        assert_eq!(rate_model("gpt-6.3-astra-high"), "gpt-6.3-astra");
        assert_eq!(rate_model("cursor-grok-4.5-low-fast"), "xai/grok-4.5");
        assert_eq!(rate_model("grok-4.5-thinking-xhigh-fast"), "xai/grok-4.5");
        assert_eq!(rate_model("gemini-4-neon-medium"), "gemini-4-neon");
        assert_eq!(rate_model("default"), "default");
    }

    #[test]
    fn jwt_account_key_matches_t3_hash() {
        // Payload: {"sub":"auth0|user_test_123"}
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhdXRoMHx1c2VyX3Rlc3RfMTIzIn0.sig";
        assert_eq!(
            account_key_from_jwt(jwt).as_deref(),
            Some("0a2321ca95dade87b8b838383ff6d3b749e478f9edf06aa1d3e3d8de935580a9")
        );
        assert_eq!(account_key_from_jwt("not-a-jwt"), None);
    }

    #[test]
    fn billed_event_identity_matches_v8() {
        let totals = TokenTotals {
            uncached: 42211,
            cached: 32064,
            cache_creation: 0,
            cache_creation_1h: 0,
            output: 10314,
            reasoning: 0,
        };
        let ident = billed_event_identity(
            None,
            1_794_271_680_917,
            "composer-2.5-fast",
            "agent-test-123",
            totals,
            Some(0.1745355),
        );
        assert_eq!(
            ident,
            r#"[1794271680917,"composer-2.5-fast","agent-test-123",{"uncachedInputTokens":42211,"cachedInputTokens":32064,"cacheCreationTokens":0,"outputTokens":10314,"reasoningTokens":0},0.1745355]"#
        );

        let int_cost = billed_event_identity(Some(42), 1000, "default", "", TokenTotals::default(), Some(2.0));
        assert_eq!(
            int_cost,
            r#"[42,1000,"default","",{"uncachedInputTokens":0,"cachedInputTokens":0,"cacheCreationTokens":0,"outputTokens":0,"reasoningTokens":0},2]"#
        );

        let null_cost = billed_event_identity(None, 1000, "default", "", TokenTotals::default(), None);
        assert!(null_cost.ends_with(",null]"));
    }

    #[test]
    fn boundary_overlap_and_pagination_dedup() {
        let s = |v: &[&str]| v.iter().map(|x| x.to_string()).collect::<Vec<_>>();
        assert_eq!(boundary_overlap(&s(&["a", "b", "c"]), &s(&["b", "c", "d"])), 2);
        assert_eq!(boundary_overlap(&s(&["a", "b"]), &s(&["c", "d"])), 0);

        let e1 = json!({
            "timestamp": "1797241560000",
            "model": "gpt-6.3-astra-high",
            "conversationId": "conv-1",
            "tokenUsage": {
                "inputTokens": 100,
                "cacheReadTokens": 500,
                "cacheWriteTokens": 20,
                "outputTokens": 50,
                "totalCents": 125.5
            }
        });
        let e2 = json!({
            "timestamp": "1797241550000",
            "model": "composer-2.5-fast",
            "conversationId": "conv-2",
            "tokenUsage": { "inputTokens": 10, "outputTokens": 5, "totalCents": 0 }
        });
        let e3_no_tokens = json!({ "timestamp": "1797241540000", "model": "default" });

        let records = parse_scope_pages(
            &[vec![e1, e2.clone()], vec![e2, e3_no_tokens]],
            Some(3),
            "acct",
            None,
            1_797_241_500_000,
            1_797_241_600_000,
        )
        .unwrap();
        assert_eq!(records.len(), 2);
        assert_eq!(records[0].model, "gpt-6.3-astra-high");
        assert_eq!(records[0].rate_model.as_deref(), Some("gpt-6.3-astra"));
        assert_eq!(records[0].reported_cost, Some(1.255));
        assert!(records[0].dedupe_key.as_deref().unwrap().starts_with("cursor-account:acct:"));
        assert!(records[0].dedupe_key.as_deref().unwrap().ends_with(":0"));
        assert_eq!(records[1].reported_cost, Some(0.0));
    }

    #[test]
    fn imports_t3_cursor_cache_into_summary() {
        let dir = std::env::temp_dir().join(format!("burn-cursor-import-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let t3_dir = dir.join(".t3").join("userdata");
        let data_dir = dir.join("data");
        fs::create_dir_all(&t3_dir).unwrap();

        let now = Local::now();
        let now_ms = now.timestamp_millis();
        let cache = json!({
            "version": 2,
            "strings": ["gpt-6.3-astra-high", "agent-1"],
            "accounts": {
                "api-key:test": {
                    "accountKey": "acct123",
                    "sinceMs": now_ms - 10_000,
                    "untilMs": now_ms,
                    "fetchedAtMs": now_ms,
                    "records": [
                        [now_ms - 1000, 0, 1, 100, 900, 50, 25, 12.34, "cursor-account:acct123:h1:0"]
                    ]
                }
            }
        });
        fs::write(t3_dir.join("usage-cursor-account-cache-v2.json"), cache.to_string()).unwrap();

        let paths = Paths::with_home(&dir, &data_dir);
        let res = importer::run_with_rates(&paths, &ModelRates::empty(), &|_| {}).unwrap();
        assert_eq!(res.total_rows, 1);

        let summary = UsageDatabase::new(paths.db_path()).summary_at(Period::Today, now).unwrap();
        assert_eq!(summary.by_provider.get(&ProviderId::Cursor).copied(), Some(12.34));
        assert_eq!(summary.cost, 12.34);
        assert_eq!(summary.tokens, 1075);

        // The 24h period rolls: usage counts for exactly a day, across midnight.
        let day = chrono::Duration::hours(24);
        let minute = chrono::Duration::minutes(1);
        let db = UsageDatabase::new(paths.db_path());
        let almost_day = db.summary_at(Period::Today, now + day - minute).unwrap();
        assert_eq!(almost_day.cost, 12.34);
        assert_eq!(almost_day.buckets.len(), 25);
        assert_eq!(db.summary_at(Period::Today, now + day + minute).unwrap().cost, 0.0);

        let _ = fs::remove_dir_all(&dir);
    }
}
