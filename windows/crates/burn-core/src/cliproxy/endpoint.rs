//! Loopback-only address of a CLIProxyAPI server.

use std::fmt;

pub const DEFAULT_PORT: u16 = 8317;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Host {
    V4,
    V6,
}

impl Host {
    pub fn as_str(self) -> &'static str {
        match self {
            Host::V4 => "127.0.0.1",
            Host::V6 => "::1",
        }
    }
}

/// Where the proxy listens. Only loopback can be expressed, so the management key never leaves
/// the machine, whatever a config file or the user types.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Endpoint {
    pub host: Host,
    pub port: u16,
}

impl Default for Endpoint {
    fn default() -> Self {
        Endpoint { host: Host::V4, port: DEFAULT_PORT }
    }
}

impl Endpoint {
    pub fn new(host: Host, port: u16) -> Option<Self> {
        (port != 0).then_some(Endpoint { host, port })
    }

    /// Parses what a user may type: `8317`, `localhost:8317`, `127.0.0.1:8317`, `[::1]:8317`,
    /// `http://localhost:8317/`. Anything but plain HTTP on loopback is rejected. `localhost` maps
    /// to 127.0.0.1 instead of being resolved, so a hosts-file entry cannot redirect it.
    pub fn parse(raw: &str) -> Option<Self> {
        let text = raw.trim();
        if text.is_empty() || text.len() > 256 {
            return None;
        }
        if text.bytes().all(|b| b.is_ascii_digit()) {
            return Endpoint::new(Host::V4, text.parse().ok()?);
        }
        let rest = match text.split_once("://") {
            Some((scheme, rest)) if scheme.eq_ignore_ascii_case("http") => rest,
            Some(_) => return None,
            None => text,
        };
        let authority = rest.strip_suffix('/').unwrap_or(rest);
        if authority.contains(['/', '?', '#', '@']) {
            return None;
        }
        let (host_part, port_part) = if let Some(inner) = authority.strip_prefix('[') {
            let (h, after) = inner.split_once(']')?;
            let port = match after {
                "" => None,
                p => Some(p.strip_prefix(':')?),
            };
            (h, port)
        } else {
            match authority.split_once(':') {
                Some((h, p)) => (h, Some(p)),
                None => (authority, None),
            }
        };
        let host = match host_part.to_ascii_lowercase().as_str() {
            "127.0.0.1" | "localhost" => Host::V4,
            "::1" => Host::V6,
            _ => return None,
        };
        let port = match port_part {
            Some(p) if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) => p.parse().ok()?,
            Some(_) => return None,
            None => DEFAULT_PORT,
        };
        Endpoint::new(host, port)
    }

    pub fn base_url(&self) -> String {
        match self.host {
            Host::V4 => format!("http://127.0.0.1:{}", self.port),
            Host::V6 => format!("http://[::1]:{}", self.port),
        }
    }

    /// A URL on this endpoint. `path` is a fixed API path from code; query values are
    /// percent-encoded here.
    pub fn url(&self, path: &str, query: &[(&str, &str)]) -> String {
        assert!(path.starts_with('/') && !path.contains("..") && !path.contains("//"), "invalid API path");
        let mut url = self.base_url() + path;
        for (i, (k, v)) in query.iter().enumerate() {
            url.push(if i == 0 { '?' } else { '&' });
            url.push_str(&encode(k));
            url.push('=');
            url.push_str(&encode(v));
        }
        url
    }

    /// Credential Manager target / Keychain account suffix for this endpoint's key.
    pub fn secret_account(&self) -> String {
        format!("{}|{}", self.host.as_str(), self.port)
    }
}

impl fmt::Display for Endpoint {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.host {
            Host::V4 => write!(f, "127.0.0.1:{}", self.port),
            Host::V6 => write!(f, "[::1]:{}", self.port),
        }
    }
}

/// RFC 3986 unreserved characters pass; everything else is percent-encoded byte by byte.
pub(crate) fn encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for b in value.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// True when `url` is plain HTTP to 127.0.0.1 or [::1]. Checked before every request.
pub(crate) fn is_loopback(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("http://") else { return false };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.contains('@') {
        return false;
    }
    let port_ok = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit());
    match authority.strip_prefix("127.0.0.1").or_else(|| authority.strip_prefix("[::1]")) {
        Some("") => true,
        Some(rest) => rest.strip_prefix(':').is_some_and(port_ok),
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_loopback_only() {
        let std = Endpoint::default();
        assert_eq!(Endpoint::parse("8317"), Some(std));
        assert_eq!(Endpoint::parse("localhost:8317"), Some(std));
        assert_eq!(Endpoint::parse("http://127.0.0.1:8317/"), Some(std));
        assert_eq!(Endpoint::parse("127.0.0.1"), Some(std));
        assert_eq!(Endpoint::parse("[::1]:9000"), Some(Endpoint { host: Host::V6, port: 9000 }));
        assert_eq!(Endpoint::parse("HTTP://[::1]"), Some(Endpoint { host: Host::V6, port: DEFAULT_PORT }));
        for bad in [
            "",
            "0",
            "70000",
            "example.com:8317",
            "192.168.1.10:8317",
            "https://127.0.0.1:8317",
            "http://user:pw@127.0.0.1:8317",
            "http://127.0.0.1:8317/v0",
            "http://127.0.0.1:8317?x=1",
            "127.0.0.2:8317",
            "localhost.evil.com:8317",
            "127.0.0.1:",
            "127.0.0.1:-1",
            "[::1]x",
        ] {
            assert_eq!(Endpoint::parse(bad), None, "accepted {bad}");
        }
    }

    #[test]
    fn urls_encode_queries() {
        let url = Endpoint::default().url("/v8/management/credentials", &[("name", "a+b&c=d/é.json")]);
        assert_eq!(url, "http://127.0.0.1:8317/v8/management/credentials?name=a%2Bb%26c%3Dd%2F%C3%A9.json");
        assert_eq!(Endpoint { host: Host::V6, port: 1 }.url("/healthz", &[]), "http://[::1]:1/healthz");
        assert!(is_loopback("http://127.0.0.1:1/x"));
        assert!(is_loopback("http://[::1]:1/x"));
        assert!(!is_loopback("https://127.0.0.1:1/x"));
        assert!(!is_loopback("http://127.0.0.1.evil.com/x"));
        assert!(!is_loopback("http://127.0.0.1:1@evil.com/x"));
        assert!(!is_loopback("http://localhost:1/x"));
        assert!(!is_loopback("http://[::1]evil.com/x"));
        assert!(!is_loopback("http://127.0.0.10:1/x"));
    }
}
