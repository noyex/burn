//! Client for a local CLIProxyAPI (management API v8, checked against 8.1.28). A port of the Mac
//! app's `Sources/Burn/CLIProxy`; docs/cliproxy-backend.md lists every route it calls.
//!
//! Security model:
//! - Only loopback (`127.0.0.1`, `::1`) over plain HTTP can be addressed (`Endpoint`).
//! - The transport ignores proxy environment variables and never follows redirects, so the
//!   management key cannot be forwarded or replayed elsewhere.
//! - The key lives in the OS secret store (`SecretStore`), never in settings or logs.
//! - A key the proxy rejected is not sent again until it changes: five failures ban the client
//!   for 30 minutes. Discovery uses only the public `/healthz` and `/` routes.
//! - Writes take a `UserAction`; background refresh code only reads.
//! - Provider tokens never reach Burn: live quota reads go through the proxy's `api-call` with a
//!   `$TOKEN$` placeholder, to fixed provider URLs only.

mod client;
mod discovery;
mod endpoint;
mod listener;
mod model;
mod quota;
mod secret;
mod transport;

pub use client::Client;
pub use discovery::{CONFIG_PATHS, ConfigHint, candidates, discover, probe};
pub use endpoint::{DEFAULT_PORT, Endpoint, Host};
pub use listener::read_listener;
pub use model::*;
pub use quota::{UpstreamCall, observed_quota, quota_calls};
#[cfg(windows)]
pub use secret::CredentialManagerStore;
pub use secret::{MemorySecretStore, SecretStore, validate_key};
pub use transport::{Request, Response, Transport, UreqTransport};
