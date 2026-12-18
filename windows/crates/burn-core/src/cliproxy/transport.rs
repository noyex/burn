//! Blocking HTTP to the local proxy, locked down for a secret-bearing API.

use super::endpoint::is_loopback;
use super::model::CliProxyError;
use std::collections::BTreeMap;
use std::fmt;
use std::sync::Arc;
use std::time::Duration;

#[derive(Clone)]
pub struct Request {
    pub method: &'static str,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
}

/// Never prints header values: one of them is the management key.
impl fmt::Debug for Request {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let path = self.url.splitn(4, '/').nth(3).unwrap_or("");
        let names: Vec<&str> = self.headers.iter().map(|(k, _)| k.as_str()).collect();
        write!(f, "{} /{} {:?}", self.method, path.split('?').next().unwrap_or(""), names)
    }
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
    }
}

#[derive(Clone, Debug)]
pub struct Response {
    pub status: u16,
    /// Header names lowercased.
    pub headers: BTreeMap<String, String>,
    pub body: Vec<u8>,
}

impl Response {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.get(&name.to_ascii_lowercase()).map(String::as_str)
    }
}

/// Sends one request to the local proxy. A fake stands in for it in tests.
pub trait Transport: Send + Sync {
    fn send(&self, request: &Request) -> Result<Response, CliProxyError>;
}

impl<T: Transport + ?Sized> Transport for Arc<T> {
    fn send(&self, request: &Request) -> Result<Response, CliProxyError> {
        (**self).send(request)
    }
}

/// ureq transport: proxy environment variables ignored (ureq reads them by default and could
/// forward the key off the machine), no redirects, bounded bodies, short timeouts.
pub struct UreqTransport {
    agent: ureq::Agent,
}

pub const MAX_BODY_BYTES: u64 = 16 * 1024 * 1024;

impl UreqTransport {
    pub fn new(timeout: Duration) -> Self {
        let config = ureq::Agent::config_builder()
            .proxy(None)
            .max_redirects(0)
            .max_redirects_will_error(false)
            .http_status_as_error(false)
            .timeout_global(Some(timeout))
            .build();
        UreqTransport { agent: ureq::Agent::new_with_config(config) }
    }
}

impl Default for UreqTransport {
    fn default() -> Self {
        UreqTransport::new(Duration::from_secs(10))
    }
}

impl Transport for UreqTransport {
    fn send(&self, request: &Request) -> Result<Response, CliProxyError> {
        if !is_loopback(&request.url) {
            return Err(CliProxyError::NonLoopback);
        }
        let mut builder = ureq::http::Request::builder().method(request.method).uri(&request.url);
        for (k, v) in &request.headers {
            builder = builder.header(k, v);
        }
        let invalid = |_| CliProxyError::InvalidArgument("Invalid request".into());
        let result = match &request.body {
            Some(body) => self.agent.run(builder.body(body.as_slice()).map_err(invalid)?),
            None => self.agent.run(builder.body(()).map_err(invalid)?),
        };
        let mut resp = result.map_err(map_error)?;
        let status = resp.status().as_u16();
        if (300..400).contains(&status) {
            return Err(CliProxyError::RedirectRefused);
        }
        let mut headers = BTreeMap::new();
        for (k, v) in resp.headers() {
            if let Ok(v) = v.to_str() {
                headers.insert(k.as_str().to_ascii_lowercase(), v.to_string());
            }
        }
        let body = resp
            .body_mut()
            .with_config()
            .limit(MAX_BODY_BYTES)
            .read_to_vec()
            .map_err(|_| CliProxyError::BadResponse)?;
        Ok(Response { status, headers, body })
    }
}

fn map_error(e: ureq::Error) -> CliProxyError {
    match e {
        ureq::Error::Timeout(_) => CliProxyError::TimedOut,
        ureq::Error::ConnectionFailed | ureq::Error::HostNotFound => CliProxyError::NotRunning,
        ureq::Error::Io(io) if io.kind() == std::io::ErrorKind::ConnectionRefused => CliProxyError::NotRunning,
        // Only the error kind: a ureq message could echo the URL or headers.
        other => CliProxyError::Transport(error_kind(&other).into()),
    }
}

fn error_kind(e: &ureq::Error) -> &'static str {
    match e {
        ureq::Error::Io(_) => "io",
        ureq::Error::BodyExceedsLimit(_) => "body too large",
        ureq::Error::Protocol(_) => "protocol",
        _ => "other",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};

    /// One-shot HTTP server on 127.0.0.1 that answers with `reply` and records what it got.
    fn serve(reply: &'static str) -> (u16, Arc<Mutex<String>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(String::new()));
        let out = seen.clone();
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 4096];
                let n = stream.read(&mut buf).unwrap_or(0);
                *out.lock().unwrap() = String::from_utf8_lossy(&buf[..n]).into_owned();
                let _ = stream.write_all(reply.as_bytes());
            }
        });
        (port, seen)
    }

    #[test]
    fn real_transport_reads_loopback_and_refuses_redirects() {
        let (port, seen) = serve(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-CPA-VERSION: 8.1.28\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{\"status\":\"ok\"}",
        );
        let t = UreqTransport::new(Duration::from_secs(5));
        let req = Request {
            method: "GET",
            url: format!("http://127.0.0.1:{port}/healthz"),
            headers: vec![("Authorization".into(), "Bearer k".into())],
            body: None,
        };
        let resp = t.send(&req).unwrap();
        assert_eq!(resp.status, 200);
        assert_eq!(resp.header("X-Cpa-Version"), Some("8.1.28"));
        assert!(seen.lock().unwrap().starts_with("GET /healthz HTTP/1.1"));

        // The redirect target is another loopback server; it must never see a request.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let target_port = listener.local_addr().unwrap().port();
        listener.set_nonblocking(true).unwrap();
        let reply: &'static str = Box::leak(
            format!(
                "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:{target_port}/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            )
            .into_boxed_str(),
        );
        let (port, _) = serve(reply);
        let req = Request { url: format!("http://127.0.0.1:{port}/v8/management/credentials"), ..req };
        assert_eq!(t.send(&req).unwrap_err(), CliProxyError::RedirectRefused);
        assert!(listener.accept().is_err(), "redirect was followed");
    }

    #[test]
    fn refuses_non_loopback_and_reports_not_running() {
        let t = UreqTransport::default();
        let req = |url: &str| Request { method: "GET", url: url.into(), headers: vec![], body: None };
        assert_eq!(t.send(&req("http://example.com/healthz")).unwrap_err(), CliProxyError::NonLoopback);
        assert_eq!(t.send(&req("https://127.0.0.1:1/healthz")).unwrap_err(), CliProxyError::NonLoopback);
        // A port that was just free: nothing listens there.
        let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let err = t.send(&req(&format!("http://127.0.0.1:{port}/healthz"))).unwrap_err();
        assert!(matches!(err, CliProxyError::NotRunning | CliProxyError::Transport(_)), "{err:?}");
    }

    #[test]
    fn debug_hides_header_values() {
        let r = Request {
            method: "GET",
            url: "http://127.0.0.1:8317/v8/management/credentials?name=x".into(),
            headers: vec![("Authorization".into(), "Bearer super-secret".into())],
            body: None,
        };
        let text = format!("{r:?}");
        assert!(!text.contains("super-secret"), "{text}");
        assert!(text.contains("/v8/management/credentials"));
    }
}
