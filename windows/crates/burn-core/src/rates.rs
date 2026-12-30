//! Port of `ModelRates.swift`: the LiteLLM price table, T3's overrides and aliases, pricing.

use crate::parsers::Speed;
use crate::paths::Paths;
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

/// Per-token prices of one speed tier.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TokenRates {
    pub input: f64,
    pub output: f64,
    pub cache_read: f64,
    pub cache_creation: f64,
    pub cache_creation_1h: f64,
}

impl TokenRates {
    pub fn scaled(&self, m: f64) -> TokenRates {
        TokenRates {
            input: self.input * m,
            output: self.output * m,
            cache_read: self.cache_read * m,
            cache_creation: self.cache_creation * m,
            cache_creation_1h: self.cache_creation_1h * m,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SpeedRates {
    pub standard: TokenRates,
    pub fast: Option<TokenRates>,
    pub ultrafast: Option<TokenRates>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ContextTier {
    pub threshold_tokens: i64,
    pub rate: SpeedRates,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModelRate {
    pub standard: TokenRates,
    pub fast: Option<TokenRates>,
    pub ultrafast: Option<TokenRates>,
    pub context_tiers: Vec<ContextTier>,
}

impl ModelRate {
    pub fn rates(&self, speed: Speed, prompt_tokens: i64) -> TokenRates {
        let tier = self.context_tiers.iter().find(|t| prompt_tokens > t.threshold_tokens).map(|t| t.rate);
        match speed {
            Speed::Standard => tier.map_or(self.standard, |t| t.standard),
            Speed::Fast => {
                tier.and_then(|t| t.fast).or(self.fast).or_else(|| tier.map(|t| t.standard)).unwrap_or(self.standard)
            }
            Speed::Ultrafast => tier
                .and_then(|t| t.ultrafast)
                .or(self.ultrafast)
                .or_else(|| tier.map(|t| t.standard))
                .unwrap_or(self.standard),
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct ModelRates {
    pub table: Arc<HashMap<String, ModelRate>>,
    pub overrides: HashMap<String, TokenRates>,
    pub aliases: HashMap<String, String>,
    /// Identifies the table, overrides and aliases; a change means stored costs are stale.
    pub hash: String,
}

pub const SOURCE_URL: &str =
    "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json";
/// T3's own rates file is trusted for this long, then Burn looks for fresher rates.
const T3_MAX_AGE_SECS: f64 = 3.0 * 24.0 * 3600.0;
const CACHE_MAX_AGE_SECS: f64 = 24.0 * 3600.0;

/// Anthropic list prices for models LiteLLM doesn't list yet; the table wins once it has them.
/// Bump `BUILTIN_VERSION` on every change so stored costs get recomputed.
pub const BUILTIN_VERSION: &str = "5";

static BUILTIN: LazyLock<HashMap<String, ModelRate>> = LazyLock::new(|| {
    let rate = |input: f64, output: f64, cache_read: f64, fast: Option<f64>| {
        // Cache writes cost 1.25x input (5 min) and 2x input (1 h).
        let std = TokenRates {
            input: input / 1e6,
            output: output / 1e6,
            cache_read: cache_read / 1e6,
            cache_creation: input * 1.25 / 1e6,
            cache_creation_1h: input * 2.0 / 1e6,
        };
        ModelRate { standard: std, fast: fast.map(|m| std.scaled(m)), ultrafast: None, context_tiers: Vec::new() }
    };
    let fable52 = rate(8.0, 40.0, 0.2, Some(2.0));
    HashMap::from([
        ("claude-fable-5-2".to_string(), fable52.clone()),
        ("claude-mythos-5-2".to_string(), fable52),
        ("claude-opus-5-6".to_string(), rate(4.0, 20.0, 0.2, Some(2.0))),
        ("claude-sonnet-5-6".to_string(), rate(2.0, 10.0, 0.1, None)),
    ])
});

/// Drops a Bedrock vendor and region prefix: `us.anthropic.claude-x` -> `claude-x`.
fn builtin_name(bare: &str) -> &str {
    bare.split_once("anthropic.").map_or(bare, |(_, name)| name)
}

const UNPRICEABLE: [&str; 6] = ["<synthetic>", "synthetic", "opus", "sonnet", "haiku", "fable"];

impl ModelRates {
    pub fn empty() -> ModelRates {
        ModelRates { hash: "empty".into(), ..Default::default() }
    }

    /// `priceUsage(...).costUsd`: a provider-reported cost wins; otherwise list price at the record's speed.
    #[allow(clippy::too_many_arguments)]
    pub fn cost(
        &self,
        model: &str,
        rate_model: Option<&str>,
        speed: Speed,
        uncached: i64,
        cached: i64,
        cache_creation: i64,
        cache_creation_1h: i64,
        output: i64,
        reported: Option<f64>,
    ) -> f64 {
        let mut model = model;
        let mut rate_model = rate_model;
        if let Some(target) = self.aliases.get(model) {
            model = target;
            rate_model = None;
        }
        let over = self.overrides.get(model.trim());
        let reported = if over.is_none() { reported.filter(|r| r.is_finite()) } else { None };
        let base = match over {
            Some(o) => Some(ModelRate { standard: *o, fast: None, ultrafast: None, context_tiers: Vec::new() }),
            None => rate_model.and_then(|rm| self.resolve(rm)).or_else(|| self.resolve(model)),
        };
        let Some(base) = base else { return reported.unwrap_or(0.0) };
        let prompt_tokens = uncached.saturating_add(cached).saturating_add(cache_creation);
        let r = base.rates(speed, prompt_tokens);
        let w1h = cache_creation_1h.max(0).min(cache_creation.max(0));
        let cache_write = (cache_creation - w1h) as f64 * r.cache_creation + w1h as f64 * r.cache_creation_1h;
        // Same summation order as T3: input + cacheRead + cacheWrite + output.
        let list = uncached as f64 * r.input + cached as f64 * r.cache_read + cache_write + output as f64 * r.output;
        let safe_list = if list.is_finite() { list } else { 0.0 };
        reported.unwrap_or(safe_list)
    }

    /// `resolveRate`: lowercase, drop a `[1m]`-style suffix, refuse bare family names.
    pub fn resolve(&self, model: &str) -> Option<ModelRate> {
        let key = strip_variant_suffix(&normalize_key(model));
        let bare = bare_name(&key);
        if bare.is_empty() || UNPRICEABLE.contains(&bare) {
            return None;
        }
        self.table
            .get(key.as_str())
            .or_else(|| BUILTIN.get(key.as_str()))
            .or_else(|| BUILTIN.get(builtin_name(bare)))
            .cloned()
    }

    /// T3's rates copy, then fresh Burn cache, then network, then any stale copy, then nothing. Blocking.
    pub fn load(paths: &Paths) -> ModelRates {
        let t3_path = t3_path(paths);
        let mut t3: Option<(ModelRates, f64)> = None;
        if let Some(e) = read_entry(&t3_path, true).filter(|e| !e.table.is_empty()) {
            t3 = Some((make(&e, paths), now_secs() - e.fetched_at_ms / 1000.0));
        }
        if let Some((r, age)) = &t3
            && *age < T3_MAX_AGE_SECS
        {
            return r.clone();
        }

        let cache = paths.rates_cache();
        let age = std::fs::metadata(&cache)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|m| SystemTime::now().duration_since(m).ok());
        if let Some(age) = age
            && age.as_secs_f64() < CACHE_MAX_AGE_SECS
            && let Some(r) = read_cache(&cache, paths)
        {
            return r;
        }
        if let Some(data) = fetch()
            && let Some(e) = parse_entry(&data, false)
        {
            let r = make(&e, paths);
            if r.table.len() > 100 {
                let _ = std::fs::create_dir_all(&paths.data_dir);
                let _ = write_atomic(&cache, &data);
                return r;
            }
        }
        read_cache(&cache, paths).or(t3.map(|(r, _)| r)).unwrap_or_else(ModelRates::empty)
    }

    /// Rates exactly as T3 has them on disk, regardless of age (verification).
    pub fn load_t3_only(paths: &Paths) -> Option<ModelRates> {
        let e = read_entry(&t3_path(paths), true).filter(|e| !e.table.is_empty())?;
        Some(make(&e, paths))
    }

    /// A bare LiteLLM document plus the settings found under `paths` (tests and fixtures).
    pub fn from_document(doc: &Value, paths: &Paths) -> ModelRates {
        let digest = Sha256::digest(serde_json::to_vec(doc).unwrap_or_default()).to_vec();
        let table = Arc::new(match doc {
            Value::Object(m) => parse_table(m),
            _ => HashMap::new(),
        });
        make(&FileEntry { table, digest, fetched_at_ms: 0.0 }, paths)
    }
}

pub fn normalize_key(model: &str) -> String {
    model.trim().to_lowercase()
}

pub fn bare_name(key: &str) -> &str {
    match key.rfind('/') {
        Some(i) => &key[i + 1..],
        None => key,
    }
}

pub fn bedrock_base_name(key: &str) -> &str {
    key.strip_prefix("anthropic.").unwrap_or(key)
}

pub fn strip_variant_suffix(key: &str) -> String {
    match key.find('[') {
        Some(i) => key[..i].to_string(),
        None => key.to_string(),
    }
}

// MARK: Parsing

/// JSON number (not a boolean), finite.
fn finite(v: Option<&Value>) -> Option<f64> {
    match v {
        Some(Value::Number(n)) => n.as_f64().filter(|d| d.is_finite()),
        _ => None,
    }
}

/// `readTokenRates`: both input and output are required (unless `fallback_output` is supplied);
/// missing cache rates scale from the standard tier, or fall back to the plain input rate.
fn read_token_rates(
    e: &Map<String, Value>,
    suffix: &str,
    standard: Option<&TokenRates>,
    fallback_output: Option<f64>,
) -> Option<TokenRates> {
    let input = finite(e.get(&format!("input_cost_per_token{suffix}")))?;
    let output = finite(e.get(&format!("output_cost_per_token{suffix}"))).or(fallback_output)?;
    let cache = |name: &str, std: fn(&TokenRates) -> f64, fallback: f64| -> f64 {
        if let Some(v) = finite(e.get(&format!("{name}{suffix}"))) {
            return v;
        }
        match standard {
            Some(s) if s.input > 0.0 => std(s) / s.input * input,
            _ => fallback,
        }
    };
    let cache_creation = cache("cache_creation_input_token_cost", |s| s.cache_creation, input);
    Some(TokenRates {
        input,
        output,
        cache_read: cache("cache_read_input_token_cost", |s| s.cache_read, input),
        cache_creation,
        cache_creation_1h: cache("cache_creation_input_token_cost_above_1hr", |s| s.cache_creation_1h, cache_creation),
    })
}

fn read_speed_rates(e: &Map<String, Value>, standard: TokenRates, prefix: &str) -> SpeedRates {
    let multiple = match e.get("provider_specific_entry") {
        Some(Value::Object(s)) => finite(s.get("fast")).filter(|f| *f > 0.0),
        _ => None,
    };
    let fast = match multiple {
        Some(m) => Some(standard.scaled(m)),
        None => read_token_rates(e, &format!("{prefix}_priority"), Some(&standard), None),
    };
    let ultrafast = read_token_rates(e, &format!("{prefix}_ultrafast"), Some(&standard), None);
    SpeedRates { standard, fast, ultrafast }
}

fn read_context_tiers(e: &Map<String, Value>, standard: TokenRates) -> Vec<ContextTier> {
    let mut thresholds = HashSet::new();
    const HEAD: &str = "input_cost_per_token_above_";
    for (key, value) in e {
        if finite(Some(value)).is_none() {
            continue;
        }
        let Some(rest) = key.strip_prefix(HEAD) else { continue };
        let digit_len = rest.bytes().take_while(u8::is_ascii_digit).count();
        if digit_len == 0 || digit_len > 7 {
            continue;
        }
        let (digits, tail) = rest.split_at(digit_len);
        if matches!(tail, "k_tokens" | "k_tokens_priority" | "k_tokens_ultrafast")
            && let Ok(k) = digits.parse::<i64>()
            && k > 0
        {
            thresholds.insert(k);
        }
    }
    let mut ks: Vec<i64> = thresholds.into_iter().collect();
    ks.sort_by(|a, b| b.cmp(a));
    ks.into_iter()
        .filter_map(|k| {
            let suffix = format!("_above_{k}k_tokens");
            let tier_base = read_token_rates(e, &suffix, Some(&standard), Some(standard.output));
            let has_explicit_speed = read_token_rates(e, &format!("{suffix}_priority"), Some(&standard), None)
                .is_some()
                || read_token_rates(e, &format!("{suffix}_ultrafast"), Some(&standard), None).is_some();
            if tier_base.is_none() && !has_explicit_speed {
                return None;
            }
            let base = tier_base.unwrap_or(standard);
            Some(ContextTier { threshold_tokens: k * 1000, rate: read_speed_rates(e, base, &suffix) })
        })
        .collect()
}

fn merge_speed_rates(a: SpeedRates, b: SpeedRates) -> Option<SpeedRates> {
    let fast = a.fast.or(b.fast);
    let ultrafast = a.ultrafast.or(b.ultrafast);
    if a.standard != b.standard
        || (b.fast.is_some() && fast != b.fast)
        || (b.ultrafast.is_some() && ultrafast != b.ultrafast)
    {
        return None;
    }
    Some(SpeedRates { standard: a.standard, fast, ultrafast })
}

fn merge_alias_rate(a: &ModelRate, b: &ModelRate) -> Option<ModelRate> {
    let speed = merge_speed_rates(
        SpeedRates { standard: a.standard, fast: a.fast, ultrafast: a.ultrafast },
        SpeedRates { standard: b.standard, fast: b.fast, ultrafast: b.ultrafast },
    )?;
    let context_tiers = if a.context_tiers.is_empty() {
        b.context_tiers.clone()
    } else if b.context_tiers.is_empty() {
        a.context_tiers.clone()
    } else {
        if a.context_tiers.len() != b.context_tiers.len() {
            return None;
        }
        let mut merged = Vec::with_capacity(a.context_tiers.len());
        for (ta, tb) in a.context_tiers.iter().zip(&b.context_tiers) {
            if ta.threshold_tokens != tb.threshold_tokens {
                return None;
            }
            merged.push(ContextTier {
                threshold_tokens: ta.threshold_tokens,
                rate: merge_speed_rates(ta.rate, tb.rate)?,
            });
        }
        merged
    };
    Some(ModelRate { standard: speed.standard, fast: speed.fast, ultrafast: speed.ultrafast, context_tiers })
}

const FIRST_PARTY_PROVIDERS: [&str; 7] = ["anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"];

/// `parseRateTable` (LiteLLM document -> normalized-name table, plus bare-name aliases preferring first-party).
pub fn parse_table(document: &Map<String, Value>) -> HashMap<String, ModelRate> {
    let mut table: HashMap<String, ModelRate> = HashMap::with_capacity(document.len());
    // Sorted so that colliding normalized names resolve the same way on every run.
    let mut names: Vec<&String> = document.keys().collect();
    names.sort();
    for name in names {
        let Value::Object(e) = &document[name] else { continue };
        let Some(standard) = read_token_rates(e, "", None, None) else { continue };
        let key = normalize_key(name);
        if key.is_empty() {
            continue;
        }
        let speed = read_speed_rates(e, standard, "");
        let context_tiers = read_context_tiers(e, standard);
        table.insert(
            key,
            ModelRate { standard: speed.standard, fast: speed.fast, ultrafast: speed.ultrafast, context_tiers },
        );
    }
    // (None, _) = ambiguous within the same tier.
    let mut candidates: HashMap<String, (Option<ModelRate>, bool)> = HashMap::new();
    for (key, rate) in &table {
        let slash = key.find('/');
        let alias = if slash.is_none() { bedrock_base_name(key) } else { bare_name(key) };
        if alias.is_empty() || alias == key || table.contains_key(alias) {
            continue;
        }
        let first_party = slash.is_some_and(|i| FIRST_PARTY_PROVIDERS.contains(&&key[..i]));
        match candidates.get_mut(alias) {
            Some((held, held_fp)) => {
                if first_party && !*held_fp {
                    *held = Some(rate.clone());
                    *held_fp = true;
                } else if first_party == *held_fp
                    && let Some(h) = held.as_ref()
                {
                    *held = merge_alias_rate(h, rate);
                }
            }
            None => {
                candidates.insert(alias.to_string(), (Some(rate.clone()), first_party));
            }
        }
    }
    for (alias, (rate, _)) in candidates {
        if let Some(rate) = rate {
            table.insert(alias, rate);
        }
    }
    table
}

struct Settings {
    overrides: HashMap<String, TokenRates>,
    aliases: HashMap<String, String>,
    /// Canonical bytes of the raw settings, for the hash.
    raw: Vec<u8>,
}

/// T3 settings: `usagePriceOverrides` (per million tokens) and `usageModelAliases`.
fn read_settings(paths: &Paths) -> Settings {
    let none = Settings { overrides: HashMap::new(), aliases: HashMap::new(), raw: Vec::new() };
    let Ok(data) = std::fs::read(paths.t3_userdata().join("settings.json")) else { return none };
    let Ok(Value::Object(root)) = serde_json::from_slice::<Value>(&data) else { return none };
    let mut overrides = HashMap::new();
    if let Some(Value::Object(m)) = root.get("usagePriceOverrides") {
        for (model, v) in m {
            let Value::Object(p) = v else { continue };
            let (Some(i), Some(o)) =
                (finite(p.get("inputCostPerMillionTokens")), finite(p.get("outputCostPerMillionTokens")))
            else {
                continue;
            };
            let cache_write = finite(p.get("cacheWriteCostPerMillionTokens")).unwrap_or(i) / 1e6;
            overrides.insert(
                model.trim().to_string(),
                TokenRates {
                    input: i / 1e6,
                    output: o / 1e6,
                    cache_read: finite(p.get("cacheReadCostPerMillionTokens")).unwrap_or(i) / 1e6,
                    cache_creation: cache_write,
                    cache_creation_1h: cache_write,
                },
            );
        }
    }
    // `resolveModelAliases`: follow chains, drop cycles. Like Swift's `as? [String: String]`, one non-string value voids all.
    let mut raw: HashMap<String, String> = HashMap::new();
    if let Some(Value::Object(m)) = root.get("usageModelAliases") {
        let all: Option<Vec<(String, String)>> =
            m.iter().map(|(k, v)| if let Value::String(s) = v { Some((k.clone(), s.clone())) } else { None }).collect();
        if let Some(all) = all {
            raw = all.into_iter().collect();
        }
    }
    let mut aliases = HashMap::new();
    for model in raw.keys() {
        let mut seen: HashSet<&str> = HashSet::from([model.as_str()]);
        let mut target = raw[model].as_str();
        while let Some(next) = raw.get(target) {
            if seen.contains(target) {
                break;
            }
            seen.insert(target);
            target = next;
        }
        if !raw.contains_key(target) {
            aliases.insert(model.clone(), target.to_string());
        }
    }
    let mut canon = Map::new();
    canon.insert("a".into(), serde_json::to_value(&raw).unwrap_or(Value::Null));
    canon.insert("o".into(), root.get("usagePriceOverrides").cloned().unwrap_or_else(|| Value::Object(Map::new())));
    let raw_bytes = serde_json::to_vec(&Value::Object(canon)).unwrap_or_default();
    Settings { overrides, aliases, raw: raw_bytes }
}

/// A parsed rates file: the table plus a content digest of the parsed prices (ignores wrapper timestamps).
struct FileEntry {
    table: Arc<HashMap<String, ModelRate>>,
    digest: Vec<u8>,
    fetched_at_ms: f64,
}

type SingleEntryCache = Option<(String, String, Arc<FileEntry>)>;

/// Holds at most one parsed rate file so Burn does not retain multiple multi-megabyte tables in memory.
static FILE_CACHE: LazyLock<Mutex<SingleEntryCache>> = LazyLock::new(|| Mutex::new(None));
// Retain the validated fetch time without keeping a multi-megabyte table alive.
static T3_FETCH: Mutex<Option<(std::path::PathBuf, String, f64)>> = Mutex::new(None);

fn hash_token_rates(h: &mut Sha256, r: Option<TokenRates>) {
    match r {
        None => h.update([0u8]),
        Some(r) => {
            h.update([1u8]);
            h.update(r.input.to_bits().to_le_bytes());
            h.update(r.output.to_bits().to_le_bytes());
            h.update(r.cache_read.to_bits().to_le_bytes());
            h.update(r.cache_creation.to_bits().to_le_bytes());
            h.update(r.cache_creation_1h.to_bits().to_le_bytes());
        }
    }
}

fn hash_table(table: &HashMap<String, ModelRate>) -> Vec<u8> {
    let mut keys: Vec<&String> = table.keys().collect();
    keys.sort();
    let mut h = Sha256::new();
    for key in keys {
        let rate = &table[key];
        h.update(key.as_bytes());
        h.update([0u8]);
        hash_token_rates(&mut h, Some(rate.standard));
        hash_token_rates(&mut h, rate.fast);
        hash_token_rates(&mut h, rate.ultrafast);
        h.update((rate.context_tiers.len() as i64).to_le_bytes());
        for tier in &rate.context_tiers {
            h.update(tier.threshold_tokens.to_le_bytes());
            hash_token_rates(&mut h, Some(tier.rate.standard));
            hash_token_rates(&mut h, tier.rate.fast);
            hash_token_rates(&mut h, tier.rate.ultrafast);
        }
    }
    h.finalize().to_vec()
}

/// `wrapped`: T3's file keeps the LiteLLM document under `document`; Burn's own cache is the bare document.
fn parse_entry(data: &[u8], wrapped: bool) -> Option<FileEntry> {
    let Value::Object(root) = serde_json::from_slice::<Value>(data).ok()? else { return None };
    let fetched_at_ms = match root.get("fetchedAtMs") {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0),
        _ => 0.0,
    };
    let table = if wrapped {
        match root.get("document") {
            Some(Value::Object(doc)) => parse_table(doc),
            _ => return None,
        }
    } else {
        parse_table(&root)
    };
    let digest = hash_table(&table);
    Some(FileEntry { table: Arc::new(table), digest, fetched_at_ms })
}

fn file_stamp(path: &Path) -> Option<(String, f64)> {
    let meta = std::fs::metadata(path).ok()?;
    let mtime = meta.modified().ok().and_then(|m| m.duration_since(UNIX_EPOCH).ok())?;
    let stamp = format!("{}|{}.{}", meta.len(), mtime.as_secs(), mtime.subsec_nanos());
    let secs = mtime.as_secs() as f64 + f64::from(mtime.subsec_nanos()) / 1e9;
    Some((stamp, secs))
}

fn read_entry(path: &Path, wrapped: bool) -> Option<Arc<FileEntry>> {
    let (stamp, _) = file_stamp(path)?;
    let key = path.to_string_lossy().into_owned();
    if let Some((k, s, e)) = FILE_CACHE.lock().ok()?.as_ref()
        && *k == key
        && *s == stamp
    {
        return Some(e.clone());
    }
    let data = std::fs::read(path).ok()?;
    let e = Arc::new(parse_entry(&data, wrapped)?);
    if let Ok(mut guard) = FILE_CACHE.lock() {
        *guard = Some((key, stamp, e.clone()));
    }
    Some(e)
}

impl ModelRates {
    /// Releases the cached parsed rate table once an import finishes so idle memory stays low.
    pub fn clear_cache() {
        if let Ok(mut guard) = FILE_CACHE.lock() {
            *guard = None;
        }
    }

    /// Validate a new T3 file once. A restored file's modification time can differ from its fetch time.
    pub fn source_stamp(paths: &Paths) -> Option<String> {
        let now = now_secs();
        let settings_stamp =
            file_stamp(&paths.t3_userdata().join("settings.json")).map(|(s, _)| s).unwrap_or_else(|| "none".into());
        let path = t3_path(paths);
        if let Some((stamp, _)) = file_stamp(&path) {
            let mut last = T3_FETCH.lock().ok()?;
            let fetched = match last.as_ref() {
                Some((p, s, time)) if p == &path && s == &stamp => *time,
                _ => {
                    let entry = read_entry(&path, true)?;
                    let time = if entry.table.is_empty() { 0.0 } else { entry.fetched_at_ms / 1000.0 };
                    *last = Some((path, stamp.clone(), time));
                    time
                }
            };
            if now - fetched < T3_MAX_AGE_SECS {
                return Some(format!("t3|{stamp}|{settings_stamp}|v{BUILTIN_VERSION}"));
            }
        }
        let cache = paths.data_dir.join("model-rates.json");
        if let Some((stamp, mtime)) = file_stamp(&cache)
            && now - mtime < CACHE_MAX_AGE_SECS
        {
            return Some(format!("cache|{stamp}|{settings_stamp}|v{BUILTIN_VERSION}"));
        }
        None
    }
}

/// The hash covers the raw rates bytes plus T3's overrides / aliases.
fn make(entry: &FileEntry, paths: &Paths) -> ModelRates {
    let s = read_settings(paths);
    let mut h = Sha256::new();
    h.update(&entry.digest);
    h.update(&s.raw);
    h.update(BUILTIN_VERSION.as_bytes());
    let hash = crate::util::hex(&h.finalize());
    ModelRates { table: entry.table.clone(), overrides: s.overrides, aliases: s.aliases, hash }
}

// MARK: Loading

fn t3_path(paths: &Paths) -> std::path::PathBuf {
    paths.t3_userdata().join("usage-model-rates.json")
}

fn now_secs() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

fn read_cache(path: &Path, paths: &Paths) -> Option<ModelRates> {
    let e = read_entry(path, false).filter(|e| !e.table.is_empty())?;
    Some(make(&e, paths))
}

/// Last failed download; offline, every import would otherwise wait up to 15 s for it again.
static LAST_FAILED_FETCH: Mutex<Option<SystemTime>> = Mutex::new(None);
const FETCH_RETRY_SECS: u64 = 3600;

fn fetch() -> Option<Vec<u8>> {
    let mut failed = LAST_FAILED_FETCH.lock().ok()?;
    if failed.is_some_and(|t| t.elapsed().is_ok_and(|e| e.as_secs() < FETCH_RETRY_SECS)) {
        return None;
    }
    match crate::limits::http::get_limited(SOURCE_URL, &[], 64 * 1024 * 1024) {
        Ok((200, body)) => {
            *failed = None;
            Some(body)
        }
        _ => {
            *failed = Some(SystemTime::now());
            None
        }
    }
}

fn write_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    std::fs::write(&tmp, data)?;
    std::fs::rename(&tmp, path).inspect_err(|_| {
        let _ = std::fs::remove_file(&tmp);
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn tmp_paths(tag: &str) -> Paths {
        let dir = std::env::temp_dir().join(format!("burn-rates-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join(".t3").join("userdata")).unwrap();
        Paths::with_home(dir.clone(), dir.join("data"))
    }

    fn write_settings(p: &Paths, v: Value) {
        std::fs::write(p.t3_userdata().join("settings.json"), serde_json::to_vec(&v).unwrap()).unwrap();
    }

    fn doc() -> Value {
        json!({
            "gpt-x": {"input_cost_per_token": 1e-6, "output_cost_per_token": 2e-6, "cache_read_input_token_cost": 1e-7,
                      "input_cost_per_token_priority": 2e-6, "output_cost_per_token_priority": 4e-6},
            "claude-y": {"input_cost_per_token": 3e-6, "output_cost_per_token": 15e-6, "provider_specific_entry": {"fast": 2}},
            "vendor/shared": {"input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6},
            "other/shared": {"input_cost_per_token": 2e-6, "output_cost_per_token": 2e-6},
            "a/same": {"input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6},
            "b/same": {"input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6},
            "broken": {"input_cost_per_token": 1e-6},
            "spec": {"sample_spec": true}
        })
    }

    #[test]
    fn list_price_and_tiers() {
        let p = tmp_paths("tiers");
        let r = ModelRates::from_document(&doc(), &p);
        let std = r.cost("gpt-x", None, Speed::Standard, 1000, 1000, 0, 0, 1000, None);
        assert!((std - (1000.0 * 1e-6 + 1000.0 * 1e-7 + 1000.0 * 2e-6)).abs() < 1e-12);
        // Priority tier: cache read scales from standard (1e-7 / 1e-6 * 2e-6).
        let fast = r.cost("gpt-x", None, Speed::Fast, 1000, 1000, 0, 0, 1000, None);
        assert!((fast - (1000.0 * 2e-6 + 1000.0 * 2e-7 + 1000.0 * 4e-6)).abs() < 1e-12);
        // Fast multiple.
        let c = r.cost("claude-y", None, Speed::Fast, 1000, 0, 0, 0, 0, None);
        assert!((c - 1000.0 * 6e-6).abs() < 1e-12);
        // No ultrafast tier: standard.
        assert_eq!(
            r.cost("gpt-x", None, Speed::Ultrafast, 1, 0, 0, 0, 0, None),
            r.cost("gpt-x", None, Speed::Standard, 1, 0, 0, 0, 0, None)
        );
        assert!(!r.table.contains_key("broken"));
    }

    #[test]
    fn suffix_case_and_unpriceable() {
        let p = tmp_paths("suffix");
        let r = ModelRates::from_document(&doc(), &p);
        let a = r.cost("GPT-X[1m]", None, Speed::Standard, 1000, 0, 0, 0, 0, None);
        assert!(a > 0.0);
        assert!(r.resolve("opus").is_none());
        assert!(r.resolve("anthropic/Sonnet").is_none());
        assert!(r.resolve("unknown-model").is_none());
        assert_eq!(r.cost("unknown-model", None, Speed::Standard, 1000, 0, 0, 0, 0, Some(0.5)), 0.5);
        assert_eq!(r.cost("unknown-model", None, Speed::Standard, 1000, 0, 0, 0, 0, None), 0.0);
    }

    #[test]
    fn reported_cost_wins_and_rate_model() {
        let p = tmp_paths("reported");
        let r = ModelRates::from_document(&doc(), &p);
        assert_eq!(r.cost("gpt-x", None, Speed::Standard, 1000, 0, 0, 0, 0, Some(0.25)), 0.25);
        assert_eq!(r.cost("gpt-x", None, Speed::Standard, 0, 0, 0, 0, 0, Some(0.25)), 0.25);
        let via = r.cost("whatever", Some("gpt-x"), Speed::Standard, 1000, 0, 0, 0, 0, None);
        assert!((via - 1e-3).abs() < 1e-12);
    }

    #[test]
    fn bare_name_aliases() {
        let p = tmp_paths("bare");
        let r = ModelRates::from_document(&doc(), &p);
        assert!(r.table.contains_key("same"), "identical rates are unambiguous");
        assert!(!r.table.contains_key("shared"), "differing rates are ambiguous");
    }

    #[test]
    fn builtin_fallback_and_table_wins() {
        let p = tmp_paths("builtin");
        let r = ModelRates::from_document(&json!({}), &p);
        let c = r.cost("claude-fable-5-2", None, Speed::Standard, 1_000_000, 0, 0, 0, 0, None);
        assert!((c - 8.0).abs() < 1e-9);
        let f = r.cost("anthropic/claude-fable-5-2[1m]", None, Speed::Fast, 1_000_000, 0, 0, 0, 0, None);
        assert!((f - 16.0).abs() < 1e-9);
        let t = ModelRates::from_document(
            &json!({"claude-fable-5-2": {"input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6}}),
            &p,
        );
        assert!((t.cost("claude-fable-5-2", None, Speed::Standard, 1_000_000, 0, 0, 0, 0, None) - 1.0).abs() < 1e-9);
    }

    #[test]
    fn builtin_prices_claude_5_6() {
        let r = ModelRates::from_document(&json!({}), &tmp_paths("builtin56"));
        // 1M each of input, cache read, 5 min write, 1 h write and output.
        let cost = |m: &str, s| r.cost(m, None, s, 1_000_000, 1_000_000, 2_000_000, 1_000_000, 1_000_000, None);
        assert!((cost("claude-opus-5-6", Speed::Standard) - 37.2).abs() < 1e-9);
        assert!((cost("claude-opus-5-6[1m]", Speed::Fast) - 74.4).abs() < 1e-9);
        assert!((cost("claude-sonnet-5-6", Speed::Standard) - 18.6).abs() < 1e-9);
        assert!((cost("anthropic/claude-sonnet-5-6", Speed::Fast) - 18.6).abs() < 1e-9);
        assert!((cost("anthropic.claude-sonnet-5-6", Speed::Standard) - 18.6).abs() < 1e-9);
        assert!((cost("bedrock/global.anthropic.claude-opus-5-6", Speed::Standard) - 37.2).abs() < 1e-9);
    }

    #[test]
    fn overrides_and_aliases() {
        let p = tmp_paths("settings");
        write_settings(
            &p,
            json!({
                "usagePriceOverrides": {" my-model ": {"inputCostPerMillionTokens": 10, "outputCostPerMillionTokens": 20}},
                "usageModelAliases": {"a": "b", "b": "gpt-x", "c": "d", "d": "c", "e": "my-model"}
            }),
        );
        let r = ModelRates::from_document(&doc(), &p);
        assert_eq!(r.aliases.get("a").map(String::as_str), Some("gpt-x"));
        assert_eq!(r.aliases.get("b").map(String::as_str), Some("gpt-x"));
        assert!(!r.aliases.contains_key("c") && !r.aliases.contains_key("d"));
        // Override ignores the reported cost and uses per-million prices (cache defaults to input).
        let c = r.cost("my-model", None, Speed::Standard, 1_000_000, 1_000_000, 0, 0, 1_000_000, Some(99.0));
        assert!((c - 40.0).abs() < 1e-9);
        // Alias to an overridden model.
        let e = r.cost("e", None, Speed::Standard, 1_000_000, 0, 0, 0, 0, None);
        assert!((e - 10.0).abs() < 1e-9);
        // Alias drops the rate model.
        let a = r.cost("a", Some("claude-y"), Speed::Standard, 1000, 0, 0, 0, 0, None);
        assert!((a - 1e-3).abs() < 1e-12);
    }

    #[test]
    fn hash_changes_with_settings() {
        let p = tmp_paths("hash");
        let h1 = ModelRates::from_document(&doc(), &p).hash;
        assert_eq!(h1, ModelRates::from_document(&doc(), &p).hash);
        write_settings(&p, json!({"usageModelAliases": {"a": "b"}}));
        assert_ne!(h1, ModelRates::from_document(&doc(), &p).hash);
    }

    #[test]
    fn restored_t3_file_does_not_extend_rate_freshness() {
        let p = tmp_paths("restored");
        let wrapped = json!({"fetchedAtMs": 1, "document": doc()});
        std::fs::write(t3_path(&p), wrapped.to_string()).unwrap();
        assert_eq!(ModelRates::source_stamp(&p), None);
        std::fs::create_dir_all(&p.data_dir).unwrap();
        std::fs::write(p.rates_cache(), doc().to_string()).unwrap();
        assert!(ModelRates::source_stamp(&p).unwrap().starts_with("cache|"));
    }

    #[test]
    fn load_prefers_fresh_t3_file() {
        let p = tmp_paths("load");
        let now_ms = now_secs() * 1000.0;
        let wrapped = json!({"fetchedAtMs": now_ms, "document": doc()});
        std::fs::write(p.t3_userdata().join("usage-model-rates.json"), serde_json::to_vec(&wrapped).unwrap()).unwrap();
        let r = ModelRates::load(&p);
        assert!(r.table.contains_key("gpt-x"));
        assert!(ModelRates::load_t3_only(&p).is_some());
        assert!(ModelRates::load_t3_only(&tmp_paths("load-none")).is_none());
    }

    #[test]
    fn context_tiers_price_long_prompts() {
        let p = tmp_paths("ctx");
        let r = ModelRates::from_document(
            &json!({
                "gemini/gemini-3.1-pro-preview": {
                    "input_cost_per_token": 2e-6,
                    "output_cost_per_token": 1.2e-5,
                    "cache_read_input_token_cost": 2e-7,
                    "input_cost_per_token_above_200k_tokens": 4e-6,
                    "output_cost_per_token_above_200k_tokens": 1.8e-5,
                    "cache_read_input_token_cost_above_200k_tokens": 4e-7
                }
            }),
            &p,
        );
        let short = r.cost("gemini-3.1-pro-preview", None, Speed::Standard, 100_000, 100_000, 0, 0, 1_000, None);
        assert!((short - (100_000.0 * 2e-6 + 100_000.0 * 2e-7 + 1_000.0 * 1.2e-5)).abs() < 1e-12);
        let long = r.cost("gemini-3.1-pro-preview", None, Speed::Standard, 100_001, 100_000, 0, 0, 1_000, None);
        assert!((long - (100_001.0 * 4e-6 + 100_000.0 * 4e-7 + 1_000.0 * 1.8e-5)).abs() < 1e-12);

        // Null, zero-k, or incomplete tier keys must not create phantom tiers that shadow lower valid tiers.
        let r2 = ModelRates::from_document(
            &json!({
                "gemini/gemini-3.1-pro-preview": {
                    "input_cost_per_token": 2e-6,
                    "output_cost_per_token": 1.2e-5,
                    "cache_read_input_token_cost": 2e-7,
                    "input_cost_per_token_above_0k_tokens": 9e-6,
                    "input_cost_per_token_above_200k_tokens": 4e-6,
                    "output_cost_per_token_above_200k_tokens": 1.8e-5,
                    "cache_read_input_token_cost_above_200k_tokens": 4e-7,
                    "input_cost_per_token_above_1000k_tokens": null,
                    "input_cost_per_token_above_500k_tokens_priority": 8e-6
                }
            }),
            &p,
        );
        let tiers: Vec<i64> =
            r2.resolve("gemini-3.1-pro-preview").unwrap().context_tiers.iter().map(|t| t.threshold_tokens).collect();
        assert_eq!(tiers, vec![200_000]);
        let very_long = r2.cost("gemini-3.1-pro-preview", None, Speed::Standard, 1_100_000, 0, 0, 0, 1_000, None);
        assert!((very_long - (1_100_000.0 * 4e-6 + 1_000.0 * 1.8e-5)).abs() < 1e-12);
    }

    #[test]
    fn cache_creation_1h_and_bedrock_alias() {
        let p = tmp_paths("cw1h");
        let r = ModelRates::from_document(
            &json!({
                "anthropic.claude-opus-5-5": {
                    "input_cost_per_token": 4e-6,
                    "output_cost_per_token": 2e-5,
                    "cache_read_input_token_cost": 2e-7,
                    "cache_creation_input_token_cost": 5e-6,
                    "cache_creation_input_token_cost_above_1hr": 8e-6,
                    "provider_specific_entry": {"fast": 2}
                }
            }),
            &p,
        );
        // Mixed 5m (400k) and 1h (600k) cache writes priced separately; resolved via bedrock bare alias.
        let std = r.cost("claude-opus-5-5", None, Speed::Standard, 0, 0, 1_000_000, 600_000, 0, None);
        assert!((std - (400_000.0 * 5e-6 + 600_000.0 * 8e-6)).abs() < 1e-12);
        // Fast tier scales both 5m and 1h cache write rates.
        let fast = r.cost("claude-opus-5-5", None, Speed::Fast, 0, 0, 1_000_000, 600_000, 0, None);
        assert!((fast - 2.0 * std).abs() < 1e-12);
        // 1h count clamped to total cache creation (and non-negative even if cache_creation < 0).
        let clamped = r.cost("claude-opus-5-5", None, Speed::Standard, 0, 0, 500_000, 900_000, 0, None);
        assert!((clamped - (500_000.0 * 8e-6)).abs() < 1e-12);
        let neg = r.cost("claude-opus-5-5", None, Speed::Standard, 0, 0, -100, 50, 0, None);
        assert!((neg - (-100.0 * 5e-6)).abs() < 1e-12);
    }
}
