//! Account discovery and the shared limit cache. Sources and reads run on worker threads.

use crate::settings::CardColor;
use crate::{LimitsError, ProviderId, ProviderLimits};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt::Write;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub type AccountId = String;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    pub id: AccountId,
    #[serde(rename = "sourceID")]
    pub source_id: String,
    pub provider: ProviderId,
    pub label: Option<String>,
    /// Epoch milliseconds, when the source reports account-specific activity.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_used_at: Option<i64>,
}

impl Account {
    /// Hex-encoded UTF-8 keeps the source and key unambiguous in persisted tile references.
    pub fn id(source_id: &str, provider: ProviderId, key: &str) -> AccountId {
        fn hex(value: &str) -> String {
            value.bytes().fold(String::with_capacity(value.len() * 2), |mut encoded, byte| {
                write!(encoded, "{byte:02x}").expect("writing to a String");
                encoded
            })
        }
        format!("{}/{}/{}", provider.as_str(), hex(source_id), hex(key))
    }

    pub fn local_source_id(provider: ProviderId) -> String {
        format!("local.{}", provider.as_str())
    }

    pub fn local_id(provider: ProviderId) -> AccountId {
        Self::id(&Self::local_source_id(provider), provider, "default")
    }
}

#[derive(Clone, Debug, Serialize)]
#[serde(tag = "state", rename_all = "camelCase")]
pub enum LimitState {
    Loading,
    Loaded {
        limits: ProviderLimits,
    },
    SignedOut,
    /// Keeps the last good value through a transient failure.
    Failed {
        message: String,
        last: Option<ProviderLimits>,
    },
}

impl LimitState {
    pub fn limits(&self) -> Option<&ProviderLimits> {
        match self {
            Self::Loaded { limits } => Some(limits),
            Self::Failed { last, .. } => last.as_ref(),
            _ => None,
        }
    }

    fn from_result(
        result: Result<ProviderLimits, LimitsError>,
        provider: ProviderId,
        last: Option<ProviderLimits>,
    ) -> Self {
        match result {
            Ok(limits) if limits.provider == provider => Self::Loaded { limits },
            Ok(_) => Self::Failed { message: LimitsError::BadResponse.to_string(), last },
            Err(LimitsError::TokenExpired | LimitsError::NotConnected) => Self::SignedOut,
            Err(error) => Self::Failed { message: error.to_string(), last },
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct AccountSnapshot {
    pub account: Account,
    pub state: LimitState,
}

type Fetch = Box<dyn FnOnce() -> Result<ProviderLimits, LimitsError> + Send>;

pub struct DiscoveredAccount {
    pub provider: ProviderId,
    /// Stable, non-secret handle within a provider and source. Must stay the same on token rotation.
    pub key: String,
    pub label: Option<String>,
    pub last_used_at: Option<i64>,
    pub fetch: Fetch,
}

#[derive(Clone)]
pub struct AccountSource {
    /// Stable source instance ID, such as a saved connection UUID prefixed with its adapter name.
    pub id: String,
    /// The complete inventory, or an error when it cannot be checked.
    pub discover: Arc<dyn Fn() -> Result<Vec<DiscoveredAccount>, LimitsError> + Send + Sync>,
}

/// A pending read and its cache generation. The app runs it outside the cache lock.
pub struct AccountRead {
    id: AccountId,
    generation: u64,
    fetch: Fetch,
}

pub struct AccountReadResult {
    id: AccountId,
    generation: u64,
    result: Result<ProviderLimits, LimitsError>,
}

impl AccountRead {
    pub fn run(self) -> AccountReadResult {
        let Self { id, generation, fetch } = self;
        let result =
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(fetch)).unwrap_or(Err(LimitsError::BadResponse));
        AccountReadResult { id, generation, result }
    }
}

#[derive(Default)]
pub struct AccountCache {
    snapshots: BTreeMap<AccountId, AccountSnapshot>,
    discovering: HashSet<String>,
    attempted_at: HashMap<String, Instant>,
    in_flight: HashMap<AccountId, u64>,
    generation: u64,
}

impl AccountCache {
    pub fn snapshots(&self) -> &BTreeMap<AccountId, AccountSnapshot> {
        &self.snapshots
    }

    pub fn local(&self, provider: ProviderId) -> Option<&LimitState> {
        self.snapshots.get(&Account::local_id(provider)).map(|snapshot| &snapshot.state)
    }

    pub fn begin_discovery(&mut self, source_id: &str, stale_after: Duration) -> bool {
        if source_id.is_empty()
            || self.attempted_at.get(source_id).is_some_and(|t| t.elapsed() < stale_after)
            || !self.discovering.insert(source_id.to_owned())
        {
            return false;
        }
        self.attempted_at.insert(source_id.to_owned(), Instant::now());
        true
    }

    /// Reconciles only this source. Returns whether to publish a snapshot and reads to start.
    pub fn finish_discovery(
        &mut self,
        source_id: &str,
        result: Result<Vec<DiscoveredAccount>, LimitsError>,
    ) -> (bool, Vec<AccountRead>) {
        if !self.discovering.remove(source_id) {
            return (false, Vec::new());
        }
        let mut changed = false;
        let discovered = match result {
            Ok(accounts) => accounts,
            Err(error) => {
                for snapshot in self.snapshots.values_mut() {
                    if snapshot.account.source_id == source_id && !self.in_flight.contains_key(&snapshot.account.id) {
                        snapshot.state = LimitState::from_result(
                            Err(error.clone()),
                            snapshot.account.provider,
                            snapshot.state.limits().cloned(),
                        );
                        changed = true;
                    }
                }
                return (changed, Vec::new());
            }
        };
        let mut ids = HashSet::new();
        let mut reads = Vec::new();
        for item in discovered.into_iter().filter(|item| !item.key.is_empty()) {
            let id = Account::id(source_id, item.provider, &item.key);
            if !ids.insert(id.clone()) {
                continue;
            }
            let account = Account {
                id: id.clone(),
                source_id: source_id.into(),
                provider: item.provider,
                label: item.label,
                last_used_at: item.last_used_at,
            };
            let snapshot = self.snapshots.entry(id.clone()).or_insert_with(|| {
                changed = true;
                AccountSnapshot { account: account.clone(), state: LimitState::Loading }
            });
            if snapshot.account != account {
                snapshot.account = account;
                changed = true;
            }
            if !self.in_flight.contains_key(&id) {
                self.generation += 1;
                self.in_flight.insert(id.clone(), self.generation);
                reads.push(AccountRead { id, generation: self.generation, fetch: item.fetch });
            }
        }
        self.snapshots.retain(|id, snapshot| {
            if snapshot.account.source_id == source_id && !ids.contains(id) {
                self.in_flight.remove(id);
                changed = true;
                return false;
            }
            true
        });
        (changed, reads)
    }

    pub fn finish_read(&mut self, read: AccountReadResult) -> bool {
        if self.in_flight.get(&read.id) != Some(&read.generation) {
            return false;
        }
        self.in_flight.remove(&read.id);
        let Some(snapshot) = self.snapshots.get_mut(&read.id) else { return false };
        snapshot.state =
            LimitState::from_result(read.result, snapshot.account.provider, snapshot.state.limits().cloned());
        true
    }
}

/// Optional overrides for an account wherever it appears.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AccountPreferences {
    pub label: Option<String>,
    pub shows_in_panel: Option<bool>,
    pub shows_in_bar: Option<bool>,
    pub card_window: Option<String>,
    pub bar_window: Option<String>,
    pub hidden_card_windows: Option<Vec<String>>,
    pub color: Option<CardColor>,
    pub icon: Option<AccountIcon>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AccountIcon {
    Person,
    Briefcase,
    Star,
    #[default]
    #[serde(other)]
    Default,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AccountGroupLayout {
    Separate,
    Compact,
    Combined,
    #[default]
    #[serde(other)]
    Stacked,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountGroup {
    pub id: String,
    pub name: String,
    #[serde(rename = "accountIDs")]
    pub account_ids: Vec<AccountId>,
    #[serde(default)]
    pub layout: AccountGroupLayout,
    #[serde(default)]
    pub color: Option<CardColor>,
    #[serde(default)]
    pub icon: Option<AccountIcon>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AccountSettings {
    pub preferences: BTreeMap<AccountId, AccountPreferences>,
    pub groups: Vec<AccountGroup>,
}

impl AccountSettings {
    pub fn normalize(&mut self) {
        let mut group_ids = HashSet::new();
        self.groups.retain(|group| !group.id.is_empty() && group_ids.insert(group.id.clone()));
        for group in &mut self.groups {
            let mut account_ids = HashSet::new();
            // Keep references through sign-out and let the same account appear in several groups.
            group.account_ids.retain(|id| !id.is_empty() && account_ids.insert(id.clone()));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::LimitWindow;

    #[test]
    fn account_ids_use_source_provider_and_opaque_key() {
        assert_eq!(Account::local_id(ProviderId::Codex), "codex/6c6f63616c2e636f646578/64656661756c74");
        assert_eq!(Account::id("proxy/a", ProviderId::Codex, "ż"), "codex/70726f78792f61/c5bc");
        assert_ne!(Account::id("a/b", ProviderId::Codex, "c"), Account::id("a", ProviderId::Codex, "b/c"));
    }

    fn limits(percent: f64) -> ProviderLimits {
        ProviderLimits {
            provider: ProviderId::Codex,
            plan: None,
            windows: vec![LimitWindow { id: "5h".into(), label: "5h".into(), percent, resets_at: None, minor: false }],
            fetched_at: 1,
        }
    }

    fn account(key: &str, result: Result<ProviderLimits, LimitsError>) -> DiscoveredAccount {
        DiscoveredAccount {
            provider: ProviderId::Codex,
            key: key.into(),
            label: Some("Work".into()),
            last_used_at: Some(12),
            fetch: Box::new(move || result),
        }
    }

    fn state<'a>(cache: &'a AccountCache, source: &str, key: &str) -> &'a LimitState {
        &cache.snapshots.get(&Account::id(source, ProviderId::Codex, key)).unwrap().state
    }

    #[test]
    fn reads_are_scoped_and_coalesced_by_id() {
        let mut cache = AccountCache::default();
        assert!(cache.begin_discovery("proxy.a", Duration::ZERO));
        assert!(!cache.begin_discovery("proxy.a", Duration::ZERO));
        let (_, reads) = cache.finish_discovery(
            "proxy.a",
            Ok(vec![
                account("same", Ok(limits(30.0))),
                account("same", Ok(limits(99.0))),
                account("another", Ok(limits(70.0))),
            ]),
        );
        assert_eq!(reads.len(), 2);
        assert_eq!(cache.snapshots().len(), 2);
        assert_eq!(
            cache.snapshots()[&Account::id("proxy.a", ProviderId::Codex, "same")].account.last_used_at,
            Some(12)
        );
        assert!(!cache.begin_discovery("proxy.a", Duration::from_secs(30)));
        assert!(cache.begin_discovery("proxy.a", Duration::ZERO));
        let (_, pending) = cache.finish_discovery(
            "proxy.a",
            Ok(vec![account("same", Ok(limits(99.0))), account("another", Ok(limits(99.0)))]),
        );
        assert!(pending.is_empty());

        assert!(cache.begin_discovery("proxy.b", Duration::ZERO));
        let (_, other) = cache.finish_discovery("proxy.b", Ok(vec![account("same", Ok(limits(40.0)))]));
        assert_eq!(other.len(), 1);
        assert_eq!(cache.snapshots().len(), 3);
        for read in other.into_iter().chain(reads) {
            assert!(cache.finish_read(read.run()));
        }
        assert_eq!(state(&cache, "proxy.a", "same").limits().unwrap().windows[0].percent, 30.0);
        assert_eq!(state(&cache, "proxy.a", "another").limits().unwrap().windows[0].percent, 70.0);
        assert_eq!(state(&cache, "proxy.b", "same").limits().unwrap().windows[0].percent, 40.0);
    }

    #[test]
    fn each_failure_retains_the_right_snapshot_and_removal_invalidates_in_flight_reads() {
        let mut cache = AccountCache::default();
        let refresh = |cache: &mut AccountCache, inventory| {
            assert!(cache.begin_discovery("proxy", Duration::ZERO));
            cache.finish_discovery("proxy", inventory).1
        };
        for read in refresh(&mut cache, Ok(vec![account("one", Ok(limits(10.0))), account("two", Ok(limits(20.0)))])) {
            assert!(cache.finish_read(read.run()));
        }
        for read in refresh(
            &mut cache,
            Ok(vec![account("one", Err(LimitsError::Http(503))), account("two", Err(LimitsError::TokenExpired))]),
        ) {
            assert!(cache.finish_read(read.run()));
        }
        assert!(
            matches!(state(&cache, "proxy", "one"), LimitState::Failed { last: Some(limits), .. } if limits.windows[0].percent == 10.0)
        );
        assert!(matches!(state(&cache, "proxy", "two"), LimitState::SignedOut));
        assert!(refresh(&mut cache, Err(LimitsError::Http(503))).is_empty());
        assert_eq!(state(&cache, "proxy", "one").limits().unwrap().windows[0].percent, 10.0);

        let old = refresh(&mut cache, Ok(vec![account("one", Ok(limits(99.0)))]));
        assert!(refresh(&mut cache, Ok(Vec::new())).is_empty());
        assert!(cache.snapshots().is_empty());
        for read in refresh(&mut cache, Ok(vec![account("one", Ok(limits(50.0)))])) {
            assert!(cache.finish_read(read.run()));
        }
        for read in old {
            assert!(!cache.finish_read(read.run()));
        }
        assert_eq!(state(&cache, "proxy", "one").limits().unwrap().windows[0].percent, 50.0);
    }
}
