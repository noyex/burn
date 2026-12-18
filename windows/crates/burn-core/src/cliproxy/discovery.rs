//! Finds a local CLIProxyAPI without a key, via the public `/healthz` and `/` routes only.
//! Management routes are never probed: each keyless request to them counts toward the proxy's
//! 30-minute ban. Mirrors `CLIProxyDiscovery.swift`.

use super::endpoint::{DEFAULT_PORT, Endpoint, Host};
use super::model::CliProxyError;
use super::transport::{Request, Transport};
use serde_json::Value;
use std::io::Read;
use std::path::Path;

/// Config files of the Homebrew service. On Windows the proxy reads `config.yaml` from its
/// working directory, so there is no fixed path; the app passes one the user picked.
pub const CONFIG_PATHS: &[&str] = &["/opt/homebrew/etc/cliproxyapi.conf", "/usr/local/etc/cliproxyapi.conf"];

/// Addresses to try, most likely first: the configured port, then the default one.
pub fn candidates(hint: Option<&ConfigHint>) -> Vec<Endpoint> {
    let mut out = Vec::new();
    for port in [hint.and_then(|h| h.port), Some(DEFAULT_PORT)].into_iter().flatten() {
        for host in [Host::V4, Host::V6] {
            let e = Endpoint { host, port };
            if !out.contains(&e) {
                out.push(e);
            }
        }
    }
    out
}

/// First candidate that answers as CLIProxyAPI. TLS listeners are not supported.
pub fn discover(hint: Option<&ConfigHint>, transport: &dyn Transport) -> Option<Endpoint> {
    if hint.is_some_and(|h| h.tls_enabled) {
        return None;
    }
    candidates(hint).into_iter().find(|e| probe(e, transport).is_ok())
}

/// Confirms CLIProxyAPI listens on `endpoint`: `/healthz` answers `{"status":"ok"}` and `/`
/// carries the server's banner. Sends no key.
pub fn probe(endpoint: &Endpoint, transport: &dyn Transport) -> Result<(), CliProxyError> {
    let get = |path: &str| -> Result<Value, CliProxyError> {
        let r =
            transport.send(&Request { method: "GET", url: endpoint.url(path, &[]), headers: vec![], body: None })?;
        if r.status != 200 {
            return Err(CliProxyError::NotCliProxy);
        }
        serde_json::from_slice(&r.body).map_err(|_| CliProxyError::NotCliProxy)
    };
    if get("/healthz")?.get("status").and_then(Value::as_str) != Some("ok") {
        return Err(CliProxyError::NotCliProxy);
    }
    if get("/")?.get("message").and_then(Value::as_str) != Some("CLI Proxy API Server") {
        return Err(CliProxyError::NotCliProxy);
    }
    Ok(())
}

/// Port and TLS flag from the proxy config. The file also holds API keys, so it is scanned line
/// by line for these keys only and nothing else is kept.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ConfigHint {
    pub port: Option<u16>,
    pub tls_enabled: bool,
}

impl ConfigHint {
    pub fn read(paths: &[&Path]) -> Option<ConfigHint> {
        for path in paths {
            let Ok(file) = std::fs::File::open(path) else { continue };
            let mut text = String::new();
            if file.take(1024 * 1024).read_to_string(&mut text).is_ok() {
                return Some(ConfigHint::parse(&text));
            }
        }
        None
    }

    /// `server.port` / `server.tls.enable` (v8 layout) or top-level `port` / `tls.enable`
    /// (legacy). The v8 value wins when both are present, as in the proxy.
    pub fn parse(text: &str) -> ConfigHint {
        let mut legacy = ConfigHint::default();
        let (mut v8_port, mut v8_tls): (Option<Option<u16>>, Option<bool>) = (None, None);
        let mut path: Vec<(usize, String)> = Vec::new();
        for raw in text.split('\n') {
            let line = raw.replace('\t', "  ");
            let trimmed = line.trim();
            if trimmed == "---" || trimmed == "..." {
                break;
            }
            if trimmed.is_empty() || trimmed.starts_with('#') || trimmed.starts_with('-') {
                continue;
            }
            let Some((key, value)) = trimmed.split_once(':') else { continue };
            let indent = line.len() - line.trim_start_matches(' ').len();
            let key = key.trim().trim_matches(['"', '\'']).to_string();
            let value = scalar(value);
            while path.last().is_some_and(|(i, _)| *i >= indent) {
                path.pop();
            }
            let keys: Vec<&str> = path.iter().map(|(_, k)| k.as_str()).chain([key.as_str()]).collect();
            match keys.as_slice() {
                ["port"] => legacy.port = value.parse().ok(),
                ["tls", "enable"] => legacy.tls_enabled = value.eq_ignore_ascii_case("true"),
                ["server", "port"] => v8_port = Some(value.parse().ok()),
                ["server", "tls", "enable"] => v8_tls = Some(value.eq_ignore_ascii_case("true")),
                _ => {}
            }
            if value.is_empty() {
                path.push((indent, key));
            }
        }
        let mut out = legacy;
        if let Some(p) = v8_port {
            out.port = p;
        }
        if let Some(t) = v8_tls {
            out.tls_enabled = t;
        }
        if out.port == Some(0) {
            out.port = None;
        }
        out
    }
}

fn scalar(raw: &str) -> String {
    let v = raw.split(" #").next().unwrap_or("");
    v.trim().trim_matches(['"', '\'']).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_v8_and_legacy_layouts() {
        let v8 = "config-version: 8\nserver:\n  # Server port\n  host: \"\"\n  port: 9001 # custom\n  tls:\n    enable: false\naccess:\n  api-keys:\n    - \"sk-never-read\"\n";
        assert_eq!(ConfigHint::parse(v8), ConfigHint { port: Some(9001), tls_enabled: false });
        let legacy = "port: 8400\ntls:\n  enable: true\nremote-management:\n  secret-key: \"$2a$10$hash\"\n";
        assert_eq!(ConfigHint::parse(legacy), ConfigHint { port: Some(8400), tls_enabled: true });
        assert_eq!(ConfigHint::parse("port: 1111\nserver:\n  port: '2222'\n").port, Some(2222));
        assert_eq!(ConfigHint::parse("upstream:\n  port: 5555\n").port, None);
        assert_eq!(ConfigHint::parse("server:\n  port: 99999\n").port, None);
        assert_eq!(ConfigHint::parse("port: 8317\n---\nport: 1\n").port, Some(8317));
    }

    #[test]
    fn reads_file_fixture() {
        let dir = std::env::temp_dir().join(format!("burn-cliproxy-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("config.yaml");
        std::fs::write(&file, "server:\n  port: 8555\n").unwrap();
        let missing = dir.join("missing");
        assert_eq!(ConfigHint::read(&[&missing, &file]).and_then(|h| h.port), Some(8555));
        assert_eq!(ConfigHint::read(&[&missing]), None);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn candidates_prefer_configured_port() {
        let list: Vec<String> = candidates(Some(&ConfigHint { port: Some(9001), ..Default::default() }))
            .iter()
            .map(|e| e.to_string())
            .collect();
        assert_eq!(list, ["127.0.0.1:9001", "[::1]:9001", "127.0.0.1:8317", "[::1]:8317"]);
        assert_eq!(candidates(None).len(), 2);
    }
}
