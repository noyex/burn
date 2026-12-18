//! The user's own taskbar widget: which accounts, in what order and groups, and how each entry
//! looks. A port of `Sources/Burn/Data/BarConfig.swift`; the JSON is the same on both systems.
//! Resolving reads only the account cache, so it never starts a fetch.

use crate::accounts::{AccountId, AccountSettings, AccountSnapshot, LimitState};
use crate::settings::{HIGHEST, pick_window};
use crate::{LimitWindow, ProviderId};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};

pub const DEFAULT_THRESHOLD: i64 = 20;
const THRESHOLDS: (i64, i64) = (1, 99);
/// Limits refresh every two minutes; a reading this old means the refreshes keep failing.
pub const STALE_AFTER_MS: i64 = 15 * 60 * 1000;

/// What an entry draws next to its icon.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BarGauge {
    #[default]
    None,
    Bar,
    Ring,
}

/// Which theme token colors an entry. `System` keeps the taskbar's own text color.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum BarTone {
    #[default]
    System,
    Accent,
    Coral,
    Mono,
    Lavender,
    Sky,
}

/// A value that doesn't parse falls back to its default instead of failing the whole file.
fn lenient<'de, D: Deserializer<'de>, T: DeserializeOwned + Default>(d: D) -> Result<T, D::Error> {
    Ok(serde_json::from_value(Value::deserialize(d)?).unwrap_or_default())
}

fn yes() -> bool {
    true
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct BarLook {
    #[serde(deserialize_with = "lenient_true")]
    pub icon: bool,
    /// The account's name before the number, to tell two accounts of one provider apart.
    #[serde(deserialize_with = "lenient")]
    pub name: bool,
    #[serde(deserialize_with = "lenient_true")]
    pub percent: bool,
    #[serde(deserialize_with = "lenient")]
    pub gauge: BarGauge,
    #[serde(deserialize_with = "lenient")]
    pub tone: BarTone,
}

fn lenient_true<'de, D: Deserializer<'de>>(d: D) -> Result<bool, D::Error> {
    Ok(serde_json::from_value(Value::deserialize(d)?).unwrap_or_else(|_| yes()))
}

impl Default for BarLook {
    fn default() -> BarLook {
        BarLook { icon: true, name: false, percent: true, gauge: BarGauge::None, tone: BarTone::System }
    }
}

impl BarLook {
    /// An entry needs something to read: a name alone says nothing, so the number comes back.
    pub fn normalized(mut self) -> BarLook {
        if !self.icon && !self.percent && self.gauge == BarGauge::None {
            self.percent = true;
        }
        self
    }
}

/// One entry: an account, or whichever account is closest to its limit.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BarItem {
    pub id: String,
    /// `None` follows the most used account instead: of `group`, of `provider`, or of all of them.
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub account: Option<AccountId>,
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub provider: Option<ProviderId>,
    /// An `AccountGroup` id: the entry follows the most used account in that group.
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
    /// A window id, or `highest`.
    #[serde(default = "highest", deserialize_with = "lenient_window")]
    pub window: String,
    /// Short text for the name, in place of the account's own label.
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub nickname: Option<String>,
    /// `None` follows the bar's default look.
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub look: Option<BarLook>,
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub low_only: Option<bool>,
    /// Percent left at or under which a low-only entry shows.
    #[serde(default, deserialize_with = "lenient", skip_serializing_if = "Option::is_none")]
    pub low_threshold: Option<i64>,
    /// Starts a new group: a divider sits before it.
    #[serde(default, deserialize_with = "lenient")]
    pub starts_group: bool,
}

fn highest() -> String {
    HIGHEST.into()
}

fn lenient_window<'de, D: Deserializer<'de>>(d: D) -> Result<String, D::Error> {
    Ok(serde_json::from_value(Value::deserialize(d)?).unwrap_or_else(|_| highest()))
}

impl BarItem {
    pub fn new(id: impl Into<String>) -> BarItem {
        BarItem {
            id: id.into(),
            account: None,
            provider: None,
            group: None,
            window: highest(),
            nickname: None,
            look: None,
            low_only: None,
            low_threshold: None,
            starts_group: false,
        }
    }
}

/// The user's own taskbar widget. Until `customized`, it shows each signed-in provider as before.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BarConfig {
    pub customized: bool,
    pub items: Vec<BarItem>,
    /// What entries look like unless they set their own.
    pub look: BarLook,
    pub low_only: bool,
    pub low_threshold: i64,
    /// Most used first within each group.
    pub sorts_by_usage: bool,
}

impl Default for BarConfig {
    fn default() -> BarConfig {
        BarConfig {
            customized: false,
            items: Vec::new(),
            look: BarLook::default(),
            low_only: false,
            low_threshold: DEFAULT_THRESHOLD,
            sorts_by_usage: false,
        }
    }
}

impl<'de> Deserialize<'de> for BarConfig {
    /// Never fails: a broken field takes its default and one unreadable entry doesn't take the rest with it.
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<BarConfig, D::Error> {
        let value = Value::deserialize(d)?;
        let field = |key: &str| value.get(key).cloned();
        fn read<T: DeserializeOwned>(v: Option<Value>) -> Option<T> {
            v.and_then(|v| serde_json::from_value(v).ok())
        }
        let mut seen = HashSet::new();
        let items = match field("items") {
            Some(Value::Array(list)) => list
                .into_iter()
                .filter_map(|v| serde_json::from_value::<BarItem>(v).ok())
                .filter(|item| seen.insert(item.id.clone()))
                .collect(),
            _ => Vec::new(),
        };
        Ok(BarConfig {
            customized: read(field("customized")).unwrap_or(false),
            items,
            look: read(field("look")).unwrap_or_default(),
            low_only: read(field("lowOnly")).unwrap_or(false),
            low_threshold: clamped(read(field("lowThreshold")).unwrap_or(DEFAULT_THRESHOLD)),
            sorts_by_usage: read(field("sortsByUsage")).unwrap_or(false),
        })
    }
}

pub fn clamped(threshold: i64) -> i64 {
    threshold.clamp(THRESHOLDS.0, THRESHOLDS.1)
}

impl BarConfig {
    pub fn look_of(&self, item: &BarItem) -> BarLook {
        item.look.unwrap_or(self.look).normalized()
    }
    pub fn is_low_only(&self, item: &BarItem) -> bool {
        item.low_only.unwrap_or(self.low_only)
    }
    pub fn threshold_of(&self, item: &BarItem) -> i64 {
        clamped(item.low_threshold.unwrap_or(self.low_threshold))
    }
}

/// One entry ready to draw.
#[derive(Clone, Debug, PartialEq)]
pub struct BarReading {
    pub item_id: String,
    pub account_id: AccountId,
    pub provider: ProviderId,
    pub name: Option<String>,
    pub window_label: String,
    /// Share used, 0–100 (may exceed 100).
    pub percent: f64,
    /// Epoch ms.
    pub resets_at: Option<i64>,
    pub look: BarLook,
    /// The last read failed or is old: the number is kept, but drawn faded.
    pub stale: bool,
    /// A divider goes before it. Never set on the first entry.
    pub starts_group: bool,
}

/// Share left as the widget rounds it, so "only when low" agrees with the number on screen.
pub fn left(percent: f64) -> i64 {
    (100.0 - percent).clamp(0.0, 100.0).round() as i64
}

pub fn is_stale(snapshot: &AccountSnapshot, now_ms: i64) -> bool {
    match &snapshot.state {
        LimitState::Failed { .. } => true,
        LimitState::Loaded { limits } => now_ms - limits.fetched_at > STALE_AFTER_MS,
        LimitState::Loading | LimitState::SignedOut => false,
    }
}

/// Accounts an entry may show: the one it names, or every candidate it follows, by id.
pub fn candidates<'a>(
    item: &BarItem,
    snapshots: &'a BTreeMap<AccountId, AccountSnapshot>,
    accounts: &AccountSettings,
) -> Vec<&'a AccountSnapshot> {
    if let Some(id) = &item.account {
        return snapshots.get(id).into_iter().collect();
    }
    let members: Option<HashSet<&AccountId>> = match &item.group {
        // A group that was deleted follows nobody rather than everybody.
        Some(group) => match accounts.groups.iter().find(|g| &g.id == group) {
            Some(found) => Some(found.account_ids.iter().collect()),
            None => return Vec::new(),
        },
        None => None,
    };
    // The map is ordered by id, so ties go to the lower id and the choice doesn't flicker.
    snapshots
        .values()
        .filter(|s| item.provider.is_none_or(|p| s.account.provider == p))
        .filter(|s| members.as_ref().is_none_or(|m| m.contains(&s.account.id)))
        .filter(|s| accounts.preferences.get(&s.account.id).and_then(|p| p.shows_in_bar) != Some(false))
        .collect()
}

fn reading(
    item: &BarItem,
    config: &BarConfig,
    snapshots: &BTreeMap<AccountId, AccountSnapshot>,
    accounts: &AccountSettings,
    now_ms: i64,
    ignoring_low: bool,
) -> Option<BarReading> {
    let mut picked: Option<(&AccountSnapshot, &LimitWindow, bool)> = None;
    for snapshot in candidates(item, snapshots, accounts) {
        let Some(w) = snapshot.state.limits().and_then(|l| pick_window(&item.window, l)) else { continue };
        let stale = is_stale(snapshot, now_ms);
        if let Some((_, current, current_stale)) = picked {
            // A fresh reading beats a stale one: an offline account shouldn't hold the spot on an old number.
            if stale && !current_stale {
                continue;
            }
            if stale == current_stale && w.percent <= current.percent {
                continue;
            }
        }
        picked = Some((snapshot, w, stale));
    }
    let (snapshot, w, stale) = picked?;
    if !ignoring_low && config.is_low_only(item) && left(w.percent) > config.threshold_of(item) {
        return None;
    }
    let label = accounts.preferences.get(&snapshot.account.id).and_then(|p| p.label.as_deref());
    let name = [item.nickname.as_deref(), label, snapshot.account.label.as_deref()]
        .into_iter()
        .flatten()
        .map(str::trim)
        .find(|s| !s.is_empty())
        .map(str::to_owned);
    Some(BarReading {
        item_id: item.id.clone(),
        account_id: snapshot.account.id.clone(),
        provider: snapshot.account.provider,
        name,
        window_label: w.label.clone(),
        percent: w.percent,
        resets_at: w.resets_at,
        look: config.look_of(item),
        stale,
        starts_group: false,
    })
}

/// What one entry would show, ignoring "only when low": for settings, to say why it is hidden.
pub fn preview(
    item: &BarItem,
    config: &BarConfig,
    snapshots: &BTreeMap<AccountId, AccountSnapshot>,
    accounts: &AccountSettings,
    now_ms: i64,
) -> Option<BarReading> {
    reading(item, config, snapshots, accounts, now_ms, true)
}

/// Turns the config and the cached account snapshots into what the widget draws. Entries
/// without data are left out, not shown as zero.
pub fn resolve(
    config: &BarConfig,
    snapshots: &BTreeMap<AccountId, AccountSnapshot>,
    accounts: &AccountSettings,
    now_ms: i64,
) -> Vec<BarReading> {
    let mut segments: Vec<Vec<BarReading>> = vec![Vec::new()];
    let mut pending_break = false;
    for item in &config.items {
        pending_break |= item.starts_group;
        let Some(r) = reading(item, config, snapshots, accounts, now_ms, false) else { continue };
        if pending_break && segments.iter().any(|s| !s.is_empty()) {
            segments.push(Vec::new());
        }
        pending_break = false;
        segments.last_mut().expect("one segment").push(r);
    }
    if config.sorts_by_usage {
        // A stable sort: equal readings keep the order the user gave them.
        for segment in &mut segments {
            segment.sort_by(|a, b| b.percent.total_cmp(&a.percent));
        }
    }
    let mut result = Vec::new();
    for (i, segment) in segments.into_iter().enumerate() {
        for (j, mut r) in segment.into_iter().enumerate() {
            r.starts_group = i > 0 && j == 0;
            result.push(r);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ProviderLimits;
    use crate::accounts::{Account, AccountGroup, AccountPreferences};

    const NOW: i64 = 1_800_000_000_000;

    fn limits(provider: ProviderId, age_ms: i64, windows: &[(&str, f64)]) -> ProviderLimits {
        ProviderLimits {
            provider,
            plan: None,
            windows: windows
                .iter()
                .map(|(id, p)| LimitWindow {
                    id: (*id).into(),
                    label: (*id).into(),
                    percent: *p,
                    resets_at: None,
                    minor: false,
                })
                .collect(),
            fetched_at: NOW - age_ms,
        }
    }

    fn account(key: &str, provider: ProviderId, label: Option<&str>) -> Account {
        Account {
            id: Account::id("proxy", provider, key),
            source_id: "proxy".into(),
            provider,
            label: label.map(Into::into),
            last_used_at: None,
        }
    }

    fn team() -> Account {
        account("team", ProviderId::Codex, Some("Team"))
    }
    fn side() -> Account {
        account("side", ProviderId::Codex, Some("Side"))
    }
    fn old() -> Account {
        account("old", ProviderId::Codex, Some("Old"))
    }
    fn claude() -> Account {
        account("default", ProviderId::Claude, None)
    }

    /// Two Codex accounts with different windows (one read two hours ago), one never loaded, and Claude.
    fn snapshots(side_state: Option<LimitState>) -> BTreeMap<AccountId, AccountSnapshot> {
        let two_hours = 2 * 3600 * 1000;
        [
            (team(), LimitState::Loaded { limits: limits(ProviderId::Codex, 0, &[("5h", 22.0), ("week", 47.0)]) }),
            (
                side(),
                side_state
                    .unwrap_or(LimitState::Loaded { limits: limits(ProviderId::Codex, two_hours, &[("week", 86.0)]) }),
            ),
            (old(), LimitState::Failed { message: "Offline".into(), last: None }),
            (claude(), LimitState::Loaded { limits: limits(ProviderId::Claude, 0, &[("5h", 38.0), ("week", 61.0)]) }),
        ]
        .into_iter()
        .map(|(account, state)| (account.id.clone(), AccountSnapshot { account, state }))
        .collect()
    }

    fn item(id: &str, account: Option<&Account>, window: &str) -> BarItem {
        BarItem {
            account: account.map(|a| a.id.clone()),
            provider: account.map(|a| a.provider),
            window: window.into(),
            ..BarItem::new(id)
        }
    }

    fn config(items: Vec<BarItem>) -> BarConfig {
        BarConfig { customized: true, items, ..BarConfig::default() }
    }

    fn run(config: &BarConfig, accounts: &AccountSettings) -> Vec<BarReading> {
        resolve(config, &snapshots(None), accounts, NOW)
    }

    fn ids(readings: &[BarReading]) -> Vec<&str> {
        readings.iter().map(|r| r.item_id.as_str()).collect()
    }

    #[test]
    fn decodes_partial_and_damaged_files() {
        let json = r#"{"customized": true, "lowThreshold": 500, "future": 1, "look": {"gauge": "spiral", "name": true},
            "items": [{"id": "a", "account": "x", "window": "5h", "look": {"gauge": "ring", "tone": "coral"}},
                      {"id": "a", "provider": "codex"},
                      {"provider": "codex"},
                      {"id": "b", "provider": "nope", "startsGroup": true, "lowOnly": true, "lowThreshold": 0},
                      {"id": "c", "group": "work"}]}"#;
        let c: BarConfig = serde_json::from_str(json).unwrap();
        assert!(c.customized);
        assert_eq!(c.items.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), ["a", "b", "c"]);
        assert_eq!(c.items[0].look.unwrap().gauge, BarGauge::Ring);
        assert_eq!(c.items[0].look.unwrap().tone, BarTone::Coral);
        assert_eq!(c.items[1].provider, None);
        assert!(c.items[1].starts_group);
        assert_eq!(c.items[2].group.as_deref(), Some("work"));
        assert_eq!(c.low_threshold, 99);
        assert_eq!(c.threshold_of(&c.items[1]), 1);
        // An unknown gauge falls back without losing the rest of the look.
        assert_eq!(c.look.gauge, BarGauge::None);
        assert!(c.look.name && c.look.icon && c.look.percent);
        assert_eq!(serde_json::from_str::<BarConfig>("{}").unwrap(), BarConfig::default());
        assert_eq!(serde_json::from_str::<BarConfig>(r#"{"items": 3}"#).unwrap(), BarConfig::default());
    }

    /// The file the Mac app writes (`BarConfigTests.sharesItsFormatWithWindows`).
    #[test]
    fn shares_its_format_with_the_mac() {
        let mut i = item("x", Some(&team()), "week");
        i.nickname = Some("T".into());
        i.look = Some(BarLook { gauge: BarGauge::Bar, ..BarLook::default() });
        i.starts_group = true;
        let c = BarConfig { sorts_by_usage: true, ..config(vec![i]) };
        let value = serde_json::to_value(&c).unwrap();
        let mut keys: Vec<_> = value.as_object().unwrap().keys().cloned().collect();
        keys.sort();
        assert_eq!(keys, ["customized", "items", "look", "lowOnly", "lowThreshold", "sortsByUsage"]);
        assert_eq!(value["items"][0]["account"], team().id);
        assert_eq!(value["items"][0]["look"]["gauge"], "bar");
        assert!(value["items"][0].get("lowOnly").is_none());
        assert_eq!(serde_json::from_value::<BarConfig>(value).unwrap(), c);
    }

    #[test]
    fn two_codex_accounts_with_stale_and_offline_data() {
        let items = vec![
            item("team", Some(&team()), "5h"),
            // Side only reports a weekly window: a 5h choice falls back to its most used one.
            item("side", Some(&side()), "5h"),
            // Never loaded: left out instead of drawn as zero.
            item("old", Some(&old()), HIGHEST),
            BarItem { account: Some("codex/signed/out".into()), ..BarItem::new("gone") },
        ];
        let r = run(&config(items), &AccountSettings::default());
        assert_eq!(ids(&r), ["team", "side"]);
        assert_eq!((r[0].percent, r[0].window_label.as_str(), r[0].stale), (22.0, "5h", false));
        assert_eq!((r[1].percent, r[1].window_label.as_str(), r[1].stale), (86.0, "week", true));
        assert_eq!(r.iter().map(|r| r.name.as_deref()).collect::<Vec<_>>(), [Some("Team"), Some("Side")]);
    }

    #[test]
    fn a_failed_read_keeps_the_last_number_marked_stale() {
        let failed =
            LimitState::Failed { message: "503".into(), last: Some(limits(ProviderId::Codex, 0, &[("week", 40.0)])) };
        let c = config(vec![item("side", Some(&side()), HIGHEST)]);
        let r = resolve(&c, &snapshots(Some(failed)), &AccountSettings::default(), NOW);
        assert_eq!((r[0].percent, r[0].stale), (40.0, true));
        assert!(resolve(&c, &snapshots(Some(LimitState::SignedOut)), &AccountSettings::default(), NOW).is_empty());
    }

    #[test]
    fn most_used_prefers_fresh_readings() {
        let codex = BarItem { provider: Some(ProviderId::Codex), ..BarItem::new("codex") };
        // Side is higher (86) but two hours old; Team's 47 is current.
        let r = run(&config(vec![codex.clone()]), &AccountSettings::default());
        assert_eq!((r[0].account_id.as_str(), r[0].percent), (team().id.as_str(), 47.0));
        let mut only = snapshots(None);
        only.remove(&team().id);
        let r = resolve(&config(vec![codex]), &only, &AccountSettings::default(), NOW);
        assert_eq!(r[0].account_id, side().id);
        let r = run(&config(vec![BarItem::new("any")]), &AccountSettings::default());
        assert_eq!(r[0].account_id, claude().id);
    }

    #[test]
    fn follows_account_groups_and_bar_preferences() {
        let mut accounts = AccountSettings {
            groups: vec![AccountGroup {
                id: "work".into(),
                name: "Work".into(),
                account_ids: vec![team().id, claude().id],
                layout: Default::default(),
                color: None,
                icon: None,
            }],
            ..Default::default()
        };
        let group = config(vec![BarItem { group: Some("work".into()), ..BarItem::new("g") }]);
        assert_eq!(run(&group, &accounts)[0].account_id, claude().id);
        // Hidden from the bar in the account's preferences: skipped when following, kept when named.
        accounts.preferences.insert(
            claude().id,
            AccountPreferences { label: Some("Mine".into()), shows_in_bar: Some(false), ..Default::default() },
        );
        assert_eq!(run(&group, &accounts)[0].account_id, team().id);
        let named = run(&config(vec![item("c", Some(&claude()), HIGHEST)]), &accounts);
        assert_eq!(named[0].name.as_deref(), Some("Mine"));
        let deleted = config(vec![BarItem { group: Some("deleted".into()), ..BarItem::new("x") }]);
        assert!(run(&deleted, &accounts).is_empty());
    }

    #[test]
    fn names_prefer_nickname_then_label_then_source() {
        let mut accounts = AccountSettings::default();
        accounts
            .preferences
            .insert(team().id, AccountPreferences { label: Some("Company".into()), ..Default::default() });
        let mut i = item("t", Some(&team()), HIGHEST);
        let name = |i: &BarItem| run(&config(vec![i.clone()]), &accounts)[0].name.clone();
        assert_eq!(name(&i).as_deref(), Some("Company"));
        i.nickname = Some("  ".into());
        assert_eq!(name(&i).as_deref(), Some("Company"));
        i.nickname = Some("Co".into());
        assert_eq!(name(&i).as_deref(), Some("Co"));
        assert_eq!(name(&item("c", Some(&claude()), HIGHEST)), None);
    }

    #[test]
    fn low_only_uses_the_rounded_share_left() {
        let none = AccountSettings::default();
        let mut c = config(vec![item("team", Some(&team()), "5h"), item("side", Some(&side()), HIGHEST)]);
        c.low_only = true;
        // Team has 78% left, Side 14%.
        assert_eq!(ids(&run(&c, &none)), ["side"]);
        c.low_threshold = 14;
        assert_eq!(ids(&run(&c, &none)), ["side"]);
        c.low_threshold = 13;
        assert!(run(&c, &none).is_empty());
        c.items[0].low_only = Some(false);
        c.items[1].low_threshold = Some(50);
        assert_eq!(ids(&run(&c, &none)), ["team", "side"]);
        assert_eq!(preview(&c.items[1], &c, &snapshots(None), &none, NOW).unwrap().percent, 86.0);
    }

    #[test]
    fn groups_sort_and_keep_their_dividers() {
        let none = AccountSettings::default();
        let mut hidden = item("old", Some(&old()), HIGHEST);
        hidden.starts_group = true;
        let mut cl = item("claude", Some(&claude()), "5h");
        cl.starts_group = true;
        let mut c = config(vec![item("team", Some(&team()), "5h"), item("side", Some(&side()), HIGHEST), hidden, cl]);
        let r = run(&c, &none);
        assert_eq!(ids(&r), ["team", "side", "claude"]);
        assert_eq!(r.iter().map(|r| r.starts_group).collect::<Vec<_>>(), [false, false, true]);
        c.sorts_by_usage = true;
        let r = run(&c, &none);
        assert_eq!(ids(&r), ["side", "team", "claude"]);
        assert_eq!(r.iter().map(|r| r.starts_group).collect::<Vec<_>>(), [false, false, true]);
        c.items[0].starts_group = true;
        assert!(!run(&c, &none)[0].starts_group);
    }

    #[test]
    fn an_entry_always_has_something_to_read() {
        let look = BarLook { icon: false, percent: false, name: true, ..BarLook::default() };
        assert!(look.normalized().percent);
        assert!(!BarLook { gauge: BarGauge::Ring, ..look }.normalized().percent);
    }
}
