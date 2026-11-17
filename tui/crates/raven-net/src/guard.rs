//! The one door to the network. Every request is built by [`HttpClient::request`], which counts
//! it and, under the loopback policy, refuses anything that is not `localhost`, `127.0.0.1` or
//! `[::1]` before a socket is opened. The refusal is recorded, so a harness can fail a test on
//! any attempt to leave the machine — the same idea as the desktop harness failing a spec on a
//! request leaving loopback.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use reqwest::{Method, RequestBuilder};
use url::Url;

use crate::server::{is_loopback_url, is_production_url};

/// What the client may reach.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Policy {
    /// Any server. Only a real run uses this.
    Open,
    /// Loopback only; anything else is refused and recorded.
    LoopbackOnly,
    /// Any server but production; a request to it is refused and recorded. A dev run
    /// (`IS_DEV=true`) uses this: its notes are dev and test notes.
    NoProduction,
}

impl Policy {
    /// `RAVEN_TUI_LOOPBACK_ONLY=1` turns the guard on; unit tests of this crate always have it on.
    pub fn from_env() -> Self {
        let forced = std::env::var("RAVEN_TUI_LOOPBACK_ONLY").is_ok_and(|value| value == "1");
        if forced || cfg!(test) { Self::LoopbackOnly } else { Self::Open }
    }

    /// The policy of a dev run: what was open stops short of production.
    #[must_use]
    pub fn for_dev(self, is_dev: bool) -> Self {
        if is_dev && self == Self::Open { Self::NoProduction } else { self }
    }

    /// Whether a request to `url` may be sent.
    fn allows(self, url: &str) -> bool {
        match self {
            Self::Open => true,
            Self::LoopbackOnly => is_loopback_url(url),
            Self::NoProduction => !is_production_url(url),
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum NetError {
    #[error("blocked a request to {0}: this run may only reach loopback")]
    NotLoopback(String),
    #[error("blocked a request to {0}: a dev run (IS_DEV) never reaches the production server")]
    Production(String),
    #[error("invalid url: {0}")]
    BadUrl(String),
    #[error("{0}")]
    Http(#[from] reqwest::Error),
}

#[derive(Debug, Default)]
struct Record {
    sent: AtomicUsize,
    blocked: Mutex<Vec<String>>,
}

/// A cheap handle: clones share the connection pool and the record.
#[derive(Clone, Debug)]
pub struct HttpClient {
    inner: reqwest::Client,
    policy: Policy,
    record: Arc<Record>,
}

impl HttpClient {
    pub fn new(policy: Policy) -> Result<Self, NetError> {
        // TLS is rustls with the ring provider and the operating system's trust store. The
        // provider is process-wide; installing it twice is refused, which is fine.
        let _ = rustls::crypto::ring::default_provider().install_default();
        let record = Arc::new(Record::default());
        let mut builder = reqwest::Client::builder();
        if policy != Policy::Open {
            // A server that may be reached must not be able to bounce the request to one that
            // may not.
            let seen = Arc::clone(&record);
            builder = builder.redirect(reqwest::redirect::Policy::custom(move |attempt| {
                if policy.allows(attempt.url().as_str()) {
                    attempt.follow()
                } else {
                    seen.blocked.lock().expect("record lock").push(attempt.url().to_string());
                    attempt.stop()
                }
            }));
        }
        if policy == Policy::LoopbackOnly {
            // A system proxy must not carry the request off the machine.
            builder = builder.no_proxy();
        }
        Ok(Self { inner: builder.build()?, policy, record })
    }

    pub fn policy(&self) -> Policy {
        self.policy
    }

    /// Starts a request. Nothing is sent until the caller awaits `send()`.
    pub fn request(&self, method: Method, url: &str) -> Result<RequestBuilder, NetError> {
        let parsed = Url::parse(url).map_err(|_| NetError::BadUrl(url.to_owned()))?;
        if !self.policy.allows(parsed.as_str()) {
            self.record.blocked.lock().expect("record lock").push(url.to_owned());
            return Err(if self.policy == Policy::NoProduction {
                NetError::Production(url.to_owned())
            } else {
                NetError::NotLoopback(url.to_owned())
            });
        }
        self.record.sent.fetch_add(1, Ordering::Relaxed);
        Ok(self.inner.request(method, parsed))
    }

    /// How many requests were let through.
    pub fn requests(&self) -> usize {
        self.record.sent.load(Ordering::Relaxed)
    }

    /// Every URL the guard refused. A harness asserts this is empty.
    pub fn blocked(&self) -> Vec<String> {
        self.record.blocked.lock().expect("record lock").clone()
    }
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;

    use super::*;
    use crate::server::PROD_API_URL;

    /// A one-shot HTTP server on an ephemeral loopback port; returns its origin.
    fn serve_once(response: &'static str) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").expect("binds");
        let origin = format!("http://{}", listener.local_addr().expect("address"));
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buffer = [0u8; 2048];
                let _ = stream.read(&mut buffer);
                let _ = stream.write_all(response.as_bytes());
            }
        });
        origin
    }

    fn runtime() -> tokio::runtime::Runtime {
        tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime")
    }

    #[test]
    fn unit_tests_always_run_under_the_guard() {
        assert_eq!(Policy::from_env(), Policy::LoopbackOnly);
    }

    #[test]
    fn a_request_off_the_machine_is_refused_and_recorded_before_any_socket() {
        let client = HttpClient::new(Policy::LoopbackOnly).expect("client");
        for url in [
            PROD_API_URL,
            "https://example.com/api/sync/pull",
            "http://localhost.example.com/",
            "http://192.168.1.10:8080/health",
        ] {
            let error = client.request(Method::GET, url).expect_err("refused");
            assert!(matches!(error, NetError::NotLoopback(_)), "{url}: {error}");
        }
        assert_eq!(client.blocked().len(), 4);
        assert_eq!(client.requests(), 0);
        assert!(matches!(client.request(Method::GET, "nonsense"), Err(NetError::BadUrl(_))));
    }

    #[test]
    fn a_dev_run_is_refused_the_production_server_before_any_socket() {
        assert_eq!(Policy::Open.for_dev(true), Policy::NoProduction);
        assert_eq!(Policy::Open.for_dev(false), Policy::Open);
        assert_eq!(Policy::LoopbackOnly.for_dev(true), Policy::LoopbackOnly, "the test guard stays on");
        let client = HttpClient::new(Policy::NoProduction).expect("client");
        let push = format!("{PROD_API_URL}/api/sync/push");
        for url in [PROD_API_URL, push.as_str()] {
            let error = client.request(Method::POST, url).expect_err("refused");
            assert!(matches!(error, NetError::Production(_)), "{url}: {error}");
        }
        assert_eq!(client.blocked(), [PROD_API_URL, push.as_str()]);
        assert_eq!(client.requests(), 0);
        // Any other server is the dev run's to reach (nothing is sent until `send()`).
        assert!(client.request(Method::GET, "http://10.0.0.2:8080/health").is_ok());
        // A redirect is followed or not by the same rule (no request is made to try it: a
        // broken guard must not be what sends this test to production).
        assert!(!Policy::NoProduction.allows(&push) && Policy::NoProduction.allows("https://example.com/"));
        assert!(!Policy::LoopbackOnly.allows("https://example.com/") && Policy::Open.allows(&push));
    }

    #[test]
    fn a_loopback_request_goes_through_and_is_counted() {
        let origin = serve_once("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
        let client = HttpClient::new(Policy::LoopbackOnly).expect("client");
        let body = runtime().block_on(async {
            let response = client
                .request(Method::GET, &format!("{origin}/health"))
                .expect("allowed")
                .send()
                .await
                .expect("sends");
            response.text().await.expect("body")
        });
        assert_eq!(body, "ok");
        assert_eq!(client.requests(), 1);
        assert!(client.blocked().is_empty());
    }

    #[test]
    fn a_redirect_off_the_machine_is_not_followed() {
        let origin = serve_once(
            "HTTP/1.1 302 Found\r\nLocation: https://example.com/elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        );
        let client = HttpClient::new(Policy::LoopbackOnly).expect("client");
        let status = runtime().block_on(async {
            client
                .request(Method::GET, &format!("{origin}/x"))
                .expect("allowed")
                .send()
                .await
                .expect("sends")
                .status()
        });
        assert_eq!(status.as_u16(), 302, "the redirect is handed back, not followed");
        assert_eq!(client.blocked(), ["https://example.com/elsewhere"]);
    }

    #[test]
    fn https_is_spoken_with_rustls() {
        // Asked of a closed loopback port, so the test itself can never leave the machine. With
        // TLS compiled in, the failure is a refused connection — not a refused scheme, which is
        // what a build without a TLS backend answers.
        let client = HttpClient::new(Policy::Open).expect("client");
        let error = runtime()
            .block_on(async {
                client.request(Method::GET, "https://127.0.0.1:9/").expect("builds").send().await
            })
            .expect_err("nothing listens on port 9");
        assert!(error.is_connect(), "expected a connection error, got {error:?}");
        assert!(!format!("{error:?}").contains("scheme"), "https is not supported: {error:?}");
    }
}
