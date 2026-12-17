//! Live rate limits of each provider. Blocking; call from a worker thread.

pub(crate) mod antigravity;
pub(crate) mod claude;
pub(crate) mod codex;
mod cursor;
pub(crate) mod http;

use crate::accounts::{Account, AccountSource, DiscoveredAccount};
use crate::model::{LimitsError, ProviderId, ProviderLimits};
use crate::paths::Paths;
use std::sync::Arc;

pub fn local_account_source(provider: ProviderId, paths: Paths) -> AccountSource {
    AccountSource {
        id: Account::local_source_id(provider),
        discover: Arc::new(move || {
            if !is_connected(provider, &paths) {
                return Ok(Vec::new());
            }
            let paths = paths.clone();
            Ok(vec![DiscoveredAccount {
                provider,
                key: "default".into(),
                label: None,
                last_used_at: None,
                fetch: Box::new(move || fetch(provider, &paths)),
            }])
        }),
    }
}

/// Cheap local check (credentials present). Never hits the network.
pub fn is_connected(provider: ProviderId, paths: &Paths) -> bool {
    match provider {
        ProviderId::Claude => claude::is_connected(paths),
        ProviderId::Codex => codex::is_connected(paths),
        ProviderId::Cursor => cursor::is_connected(paths),
        ProviderId::Antigravity => antigravity::is_connected(paths),
    }
}

pub fn fetch(provider: ProviderId, paths: &Paths) -> Result<ProviderLimits, LimitsError> {
    match provider {
        ProviderId::Claude => claude::fetch(paths),
        ProviderId::Codex => codex::fetch(paths),
        ProviderId::Cursor => cursor::fetch(paths),
        ProviderId::Antigravity => antigravity::fetch(paths),
    }
}
