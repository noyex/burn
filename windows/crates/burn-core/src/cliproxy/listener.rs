//! Strict launch guard: Burn starts CLIProxyAPI only when the config provably binds to loopback.
//! Discovery hints are deliberately too permissive to authorize a start. Mirrors
//! `CLIProxyListenerConfig.swift`.

use super::{Endpoint, Host};
use std::collections::HashMap;
use std::io::Read;
use std::path::Path;

const MAX_BYTES: u64 = 1024 * 1024;

pub fn read_listener(path: &Path) -> Option<Endpoint> {
    if !path.symlink_metadata().ok()?.is_file() {
        return None;
    }
    let mut text = String::new();
    let size = std::fs::File::open(path).ok()?.take(MAX_BYTES + 1).read_to_string(&mut text).ok()?;
    if size as u64 > MAX_BYTES {
        return None;
    }
    parse_listener(&text)
}

fn parse_listener(text: &str) -> Option<Endpoint> {
    let mut lines = Vec::new();
    for raw in text.lines() {
        if raw.chars().any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}' | '\u{feff}')) {
            return None;
        }
        let content = raw.trim_start_matches(' ');
        if content.is_empty() || content.starts_with('#') {
            continue;
        }
        if content.starts_with("---") || content.starts_with("...") {
            return None;
        }
        let entry = content.strip_prefix("- ").unwrap_or(content).trim_start_matches(' ');
        let (key, value) = match entry.split_once(':') {
            Some((key, rest))
                if !key.is_empty()
                    && key.bytes().all(|c| c.is_ascii_alphanumeric() || b"_.-/".contains(&c))
                    && (rest.is_empty() || rest.starts_with(' ')) =>
            {
                (Some(key), rest.trim_start_matches(' '))
            }
            _ => (None, entry),
        };
        if !inline_scalar(value) {
            return None;
        }
        let item = content == "-" || content.starts_with("- ");
        lines.push(Line {
            indent: raw.len() - content.len(),
            key: (!item).then_some(key).flatten(),
            item,
            value: if value.starts_with('#') { "" } else { value.split(" #").next()?.trim() },
        });
    }
    if lines.first()?.indent != 0 {
        return None;
    }
    let root = mapping(&lines)?;
    if root.get("config-version").is_some_and(|entry| entry.value != "8" || !entry.children.is_empty()) {
        return None;
    }
    let server = match root.get("server") {
        Some(entry) if entry.value.is_empty() => mapping(entry.children)?,
        Some(_) => return None,
        None => HashMap::new(),
    };
    let host = server.get("host").or_else(|| root.get("host"))?;
    if !host.children.is_empty() {
        return None;
    }
    // The upstream listener builds host:port directly; config IPv6 uses brackets.
    let address = match host.value {
        "127.0.0.1" | "\"127.0.0.1\"" | "'127.0.0.1'" => Host::V4,
        "\"[::1]\"" | "'[::1]'" => Host::V6,
        _ => return None,
    };
    let port = server.get("port").or_else(|| root.get("port"))?;
    if !port.children.is_empty() || port.value.starts_with('0') || !port.value.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    if let Some(tls) = server.get("tls").or_else(|| root.get("tls"))
        && (!tls.value.is_empty()
            || mapping(tls.children)?.get("enable").is_some_and(|e| !e.children.is_empty() || e.value != "false"))
    {
        return None;
    }
    Endpoint::new(address, port.value.parse().ok()?)
}

struct Line<'a> {
    indent: usize,
    key: Option<&'a str>,
    /// A sequence entry (`- x`). YAML lets these sit at their parent key's indent.
    item: bool,
    value: &'a str,
}

struct Entry<'a> {
    value: &'a str,
    children: &'a [Line<'a>],
}

fn mapping<'a>(mut lines: &'a [Line<'a>]) -> Option<HashMap<&'a str, Entry<'a>>> {
    let mut entries = HashMap::new();
    let Some(indent) = lines.first().map(|line| line.indent) else { return Some(entries) };
    while let Some((line, remaining)) = lines.split_first() {
        let next = remaining
            .iter()
            .position(|line| line.indent < indent || (line.indent == indent && !line.item))
            .unwrap_or(remaining.len());
        let (children, rest) = remaining.split_at(next);
        if line.indent != indent || entries.insert(line.key?, Entry { value: line.value, children }).is_some() {
            return None;
        }
        lines = rest;
    }
    Some(entries)
}

/// Exclude YAML forms that could make a line part of a different document or mapping.
fn inline_scalar(value: &str) -> bool {
    if value.starts_with(['*', '&', '!', '|', '>', '?', ':', '%', '@', '`']) {
        return false;
    }
    let mut quote = None;
    let mut escaped = false;
    let mut brackets = Vec::new();
    let mut previous = ' ';
    for ch in value.chars() {
        if let Some(active) = quote {
            if escaped {
                escaped = false;
            } else if ch == '\\' && active == '"' {
                escaped = true;
            } else if ch == active {
                quote = None;
            }
        } else {
            match ch {
                '#' if previous == ' ' => break,
                '"' | '\'' => quote = Some(ch),
                '[' | '{' => brackets.push(ch),
                ']' if brackets.pop() != Some('[') => return false,
                '}' if brackets.pop() != Some('{') => return false,
                _ => {}
            }
        }
        previous = ch;
    }
    quote.is_none() && brackets.is_empty()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The shape of CLIProxyAPI v8.1.28's `config.example.yaml`: an empty `server.host` binds every
    /// interface.
    fn example(host: &str) -> String {
        format!(
            "# Configuration template using the v8 layout.\nconfig-version: 8\n\nmodels:\n  catalog: \"\"\n\n\
             server:\n  # Default is empty (\"\") to bind all interfaces (IPv4 + IPv6).\n  host: {host}\n\n  # Server port\n\
             \x20 port: 8317\n  response-compression:\n    enabled: true\n  trusted-proxies: []\n  # trusted-proxies:\n\
             \x20 #   - 127.0.0.1\n  tls:\n    enable: false\n    cert: \"\"\n\nmanagement:\n  allow-remote: false\n\
             \x20 secret-key: \"\"\n\naccess:\n  api-keys:\n    - \"your-api-key-1\"\n\noauth:\n  auth-dir: \"~/.cli-proxy-api\"\n"
        )
    }

    fn v4(port: u16) -> Option<Endpoint> {
        Endpoint::new(Host::V4, port)
    }

    #[test]
    fn default_example_listens_everywhere_and_is_refused() {
        assert_eq!(parse_listener(&example("\"\"")), None);
        for host in ["0.0.0.0", "localhost", "\"192.168.1.4\""] {
            assert_eq!(parse_listener(&example(host)), None, "{host}");
        }
    }

    #[test]
    fn explicit_loopback_is_accepted() {
        assert_eq!(parse_listener(&example("\"127.0.0.1\"")), v4(8317));
        assert_eq!(parse_listener(&example("127.0.0.1 # local only")), v4(8317));
        assert_eq!(parse_listener(&example("'[::1]'")), Endpoint::new(Host::V6, 8317));
        assert_eq!(parse_listener(&example("\"127.0.0.1\"").replace('\n', "\r\n")), v4(8317));
        assert_eq!(parse_listener("server:\n  host: 127.0.0.1\n  port: 9001\napi-keys:\n- \"k\"\n"), v4(9001));
        assert_eq!(parse_listener("host: \"127.0.0.1\"\nport: 8400\n"), v4(8400));
    }

    #[test]
    fn ambiguous_or_unsupported_yaml_is_refused() {
        let base = "config-version: 8\nserver:\n  host: \"127.0.0.1\"\n  port: 8317\n";
        assert_eq!(parse_listener(base), v4(8317));
        let refused = [
            ("v8 wins over legacy", "host: \"127.0.0.1\"\nport: 8317\nserver:\n  host: \"\"\n".to_owned()),
            ("second document", format!("{base}---\nserver:\n  host: \"\"\n")),
            ("document end", format!("{base}...\n")),
            ("anchor", format!("defaults: &d\n  host: \"\"\n{base}")),
            ("alias", format!("{base}management: *m\n")),
            ("root merge", format!("{base}<<: {{server: {{host: \"\"}}}}\n")),
            ("server merge", "server:\n  <<: *x\n  host: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
            ("flow server", "server: {host: \"127.0.0.1\", port: 8317}\n".to_owned()),
            ("duplicate host", "server:\n  host: \"127.0.0.1\"\n  host: \"\"\n  port: 8317\n".to_owned()),
            ("duplicate server", format!("{base}server:\n  host: \"\"\n")),
            ("tab", "server:\n\thost: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
            ("tls", format!("{base}  tls:\n    enable: true\n")),
            ("quoted port", "server:\n  host: \"127.0.0.1\"\n  port: \"8317\"\n".to_owned()),
            ("no port", "server:\n  host: \"127.0.0.1\"\n".to_owned()),
            ("port out of range", "server:\n  host: \"127.0.0.1\"\n  port: 70000\n".to_owned()),
            ("continued scalar", "server:\n  host: 127.0.0.1\n    0.0.0.0\n  port: 8317\n".to_owned()),
            ("open quote", "server:\n  host: \"127.0.0.1\n  port: 8317\n".to_owned()),
            ("explicit key", "? server\n: {host: \"\"}\n".to_owned()),
            ("quoted key", "\"server\":\n  host: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
            ("tag", "server: !!map\n  host: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
            ("block scalar", "server:\n  host: |\n    127.0.0.1\n  port: 8317\n".to_owned()),
            ("other version", "config-version: 9\nserver:\n  host: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
            ("indented root", "  server:\n    host: \"127.0.0.1\"\n    port: 8317\n".to_owned()),
            ("byte order mark", "\u{feff}server:\n  host: \"127.0.0.1\"\n  port: 8317\n".to_owned()),
        ];
        for (name, text) in refused {
            assert_eq!(parse_listener(&text), None, "{name}");
        }
    }

    #[test]
    fn reads_only_a_regular_bounded_file_and_leaves_it_untouched() {
        let dir = std::env::temp_dir().join(format!(
            "burn-listener-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let config = dir.join("config.yaml");
        let text = example("\"127.0.0.1\"");
        std::fs::write(&config, &text).unwrap();
        assert_eq!(read_listener(&config), v4(8317));
        assert_eq!(std::fs::read_to_string(&config).unwrap(), text);
        assert_eq!(read_listener(&dir), None);
        assert_eq!(read_listener(&dir.join("missing.yaml")), None);
        let huge = dir.join("huge.yaml");
        std::fs::write(&huge, format!("{text}{}", "# padding\n".repeat(110_000))).unwrap();
        assert_eq!(read_listener(&huge), None);
        #[cfg(unix)]
        {
            let link = dir.join("link.yaml");
            std::os::unix::fs::symlink(&config, &link).unwrap();
            assert_eq!(read_listener(&link), None);
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
