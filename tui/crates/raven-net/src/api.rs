//! Requests to our own API — a port of `shared/notesEngine/src/apiFetch.ts` and
//! `sync/request.ts`, on top of the guarded [`HttpClient`].
//!
//! The server address and the API token are shared by every clone of an [`ApiClient`], so a
//! change made in settings reaches the next request at once (the TypeScript `setApiToken`).
//! The token is attached by [`ApiClient::auth_for`] only when the URL is on our API's origin:
//! it never travels to a presigned object-store URL or anything else a response points at.

use std::sync::{Arc, RwLock};
use std::time::Duration;

use raven_store::Secret;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use reqwest::{Method, StatusCode};
use serde::de::DeserializeOwned;
use url::Url;

use crate::guard::{HttpClient, NetError};

/// A stuck connection must release the scheduler so the next run can retry (`syncFetch`).
pub const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);
/// Attachments are up to 64 MB; they get longer.
pub const BLOB_TIMEOUT: Duration = Duration::from_secs(300);

#[derive(Debug, thiserror::Error)]
pub enum ApiError {
    /// A 401: the server has `RAVEN_API_TOKEN` set and ours is missing or wrong.
    #[error("the server rejected the api token (401) for {url}")]
    TokenRejected { url: String },
    /// Connection refused, DNS, TLS, timeout. The URL is named so a wrong address is obvious.
    #[error("network error for {url}: {message}")]
    Network { url: String, message: String },
    /// An error the API described itself (`{code, message}`).
    #[error("{message}")]
    Api { status: u16, code: String, message: String },
    #[error("{status} for {url}: {body}")]
    Status { status: u16, url: String, body: String },
    #[error("the server's answer for {url} was not understood: {message}")]
    Decode { url: String, message: String },
    #[error(transparent)]
    Guard(#[from] NetError),
}

impl ApiError {
    /// `isApiTokenRejected`: a settings problem, not a connectivity one.
    pub fn is_token_rejected(&self) -> bool {
        match self {
            Self::TokenRejected { .. } => true,
            Self::Api { status, code, .. } => *status == 401 || code == "UNAUTHORIZED",
            Self::Status { status, .. } => *status == 401,
            _ => false,
        }
    }
}

/// `encodeURIComponent`: everything but `A–Z a–z 0–9 - _ . ! ~ * ' ( )` is percent-encoded.
pub fn encode_uri_component(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-_.!~*'()".contains(&byte) {
            out.push(char::from(byte));
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// Normalises a typed server address to an origin (`parseServerUrl` in `config.ts`), or says
/// what is wrong with it in words a settings screen can show.
pub fn parse_server_url(input: &str) -> Result<String, &'static str> {
    let url = Url::parse(input.trim()).map_err(|_| "enter a full address, e.g. https://api.example.com")?;
    if !matches!(url.scheme(), "http" | "https") {
        return Err("use an http:// or https:// address.");
    }
    if url.host_str().is_none_or(str::is_empty) {
        return Err("enter a full address, e.g. https://api.example.com");
    }
    Ok(url.origin().ascii_serialization())
}

#[derive(Debug)]
struct Shared {
    base: RwLock<String>,
    token: RwLock<Secret>,
}

/// A cheap handle: clones share the connection pool, the server address and the token.
#[derive(Clone, Debug)]
pub struct ApiClient {
    http: HttpClient,
    shared: Arc<Shared>,
}

fn network(url: &str, error: &reqwest::Error) -> ApiError {
    let message = if error.is_timeout() {
        "timed out".to_owned()
    } else {
        // reqwest's own text repeats the URL; the cause underneath says what went wrong.
        let mut source: &dyn std::error::Error = error;
        while let Some(next) = source.source() {
            source = next;
        }
        source.to_string()
    };
    ApiError::Network { url: url.to_owned(), message }
}

impl ApiClient {
    pub fn new(http: HttpClient, base: &str, token: Secret) -> Self {
        let base = base.trim_end_matches('/').to_owned();
        Self { http, shared: Arc::new(Shared { base: RwLock::new(base), token: RwLock::new(token) }) }
    }

    pub fn http(&self) -> &HttpClient {
        &self.http
    }

    /// The API origin, without a trailing slash.
    pub fn base(&self) -> String {
        self.shared.base.read().expect("api lock").clone()
    }

    pub fn set_base(&self, base: &str) {
        *self.shared.base.write().expect("api lock") = base.trim_end_matches('/').to_owned();
    }

    pub fn set_token(&self, token: Secret) {
        *self.shared.token.write().expect("api lock") = token;
    }

    pub fn has_token(&self) -> bool {
        !self.shared.token.read().expect("api lock").is_empty()
    }

    /// The `Authorization` value for a request to `url`: the token when one is set and `url` is
    /// on our API, nothing otherwise (`authHeadersFor`).
    pub fn auth_for(&self, url: &str) -> Option<String> {
        let base = self.base();
        if base.is_empty() {
            return None;
        }
        let ours = url == base
            || url.strip_prefix(&base).is_some_and(|rest| rest.starts_with('/') || rest.starts_with('?'));
        let token = self.shared.token.read().expect("api lock");
        (ours && !token.is_empty()).then(|| format!("Bearer {}", token.expose()))
    }

    /// One JSON call to `path` on our API (`apiFetch`): the token rides along, a 401 is
    /// [`ApiError::TokenRejected`], and the answer's `data` is returned.
    pub async fn fetch<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<String>,
    ) -> Result<T, ApiError> {
        self.fetch_with(method, path, body, None).await
    }

    /// [`ApiClient::fetch`] with an `Accept` header (Google's start route answers JSON only to
    /// a client that asks for it).
    pub async fn fetch_with<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<String>,
        accept: Option<&str>,
    ) -> Result<T, ApiError> {
        let url = format!("{}{path}", self.base());
        let mut request = self
            .http
            .request(method, &url)?
            .timeout(REQUEST_TIMEOUT)
            .header(CONTENT_TYPE, "application/json");
        if let Some(accept) = accept {
            request = request.header(reqwest::header::ACCEPT, accept);
        }
        if let Some(auth) = self.auth_for(&url) {
            request = request.header(AUTHORIZATION, auth);
        }
        if let Some(body) = body {
            request = request.body(body);
        }
        let response = request.send().await.map_err(|error| network(&url, &error))?;
        let status = response.status();
        if !status.is_success() {
            if status == StatusCode::UNAUTHORIZED {
                return Err(ApiError::TokenRejected { url });
            }
            // Error bodies are not always JSON (the router's 404 is plain text).
            let text = response.text().await.unwrap_or_default();
            #[derive(serde::Deserialize)]
            struct Described {
                code: String,
                message: String,
            }
            return Err(match serde_json::from_str::<Described>(&text) {
                Ok(described) => ApiError::Api {
                    status: status.as_u16(),
                    code: described.code,
                    message: described.message,
                },
                Err(_) => {
                    ApiError::Status { status: status.as_u16(), url, body: text.chars().take(300).collect() }
                }
            });
        }
        #[derive(serde::Deserialize)]
        struct Envelope<T> {
            data: T,
        }
        let bytes = response.bytes().await.map_err(|error| network(&url, &error))?;
        serde_json::from_slice::<Envelope<T>>(&bytes)
            .map(|envelope| envelope.data)
            .map_err(|error| ApiError::Decode { url, message: error.to_string() })
    }

    /// `resolveLinearIssue` of `shared/ui/src/lib/linearIssues.ts` (K7): the title of a Linear
    /// issue, through the accounts connected on the server. `Ok(None)` when it has none.
    pub async fn linear_issue_title(
        &self,
        identifier: &str,
        workspace: &str,
    ) -> Result<Option<String>, ApiError> {
        #[derive(serde::Deserialize)]
        struct Issue {
            #[serde(default)]
            title: Option<String>,
        }
        let path = format!(
            "/api/connections/linear/issues/{}?workspace={}",
            encode_uri_component(identifier),
            encode_uri_component(workspace)
        );
        let issue: Issue = self.fetch(Method::GET, &path, None).await?;
        Ok(issue.title.filter(|title| !title.is_empty()))
    }

    /// PUTs raw bytes to `url` (a blob upload).
    pub async fn upload(&self, url: &str, bytes: Vec<u8>, content_type: &str) -> Result<(), ApiError> {
        let mut request = self
            .http
            .request(Method::PUT, url)?
            .timeout(BLOB_TIMEOUT)
            .header(CONTENT_TYPE, content_type)
            .body(bytes);
        if let Some(auth) = self.auth_for(url) {
            request = request.header(AUTHORIZATION, auth);
        }
        let response = request.send().await.map_err(|error| network(url, &error))?;
        Self::blob_status(url, response.status())
    }

    /// GETs the bytes at `url` (a blob download).
    pub async fn download(&self, url: &str) -> Result<Vec<u8>, ApiError> {
        let mut request = self.http.request(Method::GET, url)?.timeout(BLOB_TIMEOUT);
        if let Some(auth) = self.auth_for(url) {
            request = request.header(AUTHORIZATION, auth);
        }
        let response = request.send().await.map_err(|error| network(url, &error))?;
        Self::blob_status(url, response.status())?;
        let bytes = response.bytes().await.map_err(|error| network(url, &error))?;
        Ok(bytes.to_vec())
    }

    fn blob_status(url: &str, status: StatusCode) -> Result<(), ApiError> {
        if status.is_success() {
            Ok(())
        } else if status == StatusCode::UNAUTHORIZED {
            Err(ApiError::TokenRejected { url: url.to_owned() })
        } else {
            Err(ApiError::Status { status: status.as_u16(), url: url.to_owned(), body: String::new() })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::guard::Policy;

    fn client(base: &str, token: &str) -> ApiClient {
        ApiClient::new(HttpClient::new(Policy::LoopbackOnly).expect("client"), base, Secret::new(token))
    }

    /// The cases of `authHeadersFor`: the token goes to our API's origin and nowhere else.
    #[test]
    fn the_token_is_attached_only_on_our_own_origin() {
        let api = client("http://127.0.0.1:8080/", "s3cret");
        assert_eq!(api.base(), "http://127.0.0.1:8080");
        for ours in [
            "http://127.0.0.1:8080",
            "http://127.0.0.1:8080/api/sync/pull?cursor=0",
            "http://127.0.0.1:8080?x=1",
            "http://127.0.0.1:8080/api/files/a/content",
        ] {
            assert_eq!(api.auth_for(ours).as_deref(), Some("Bearer s3cret"), "{ours}");
        }
        for foreign in [
            "http://127.0.0.1:9000/twozero2/files/a/original.png?X-Amz-Signature=abc",
            "http://127.0.0.1:80801/api",
            "http://127.0.0.1:8080.example.com/api",
            "https://127.0.0.1:8080/api",
            "http://localhost:8080/api",
        ] {
            assert_eq!(api.auth_for(foreign), None, "{foreign}");
        }
        assert_eq!(client("http://127.0.0.1:8080", "").auth_for("http://127.0.0.1:8080/api"), None);
        assert_eq!(client("", "s3cret").auth_for("http://127.0.0.1:8080/api"), None);
    }

    #[test]
    fn a_saved_token_or_server_reaches_every_clone_at_once() {
        let api = client("http://127.0.0.1:1", "");
        let other = api.clone();
        api.set_token(Secret::new("new"));
        api.set_base("http://localhost:2/");
        assert!(other.has_token());
        assert_eq!(other.auth_for("http://localhost:2/api/x").as_deref(), Some("Bearer new"));
        assert!(!format!("{other:?}").contains("new"), "the token is not in the debug output");
    }

    #[test]
    fn encodes_like_encode_uri_component() {
        assert_eq!(encode_uri_component("image/png"), "image%2Fpng");
        assert_eq!(encode_uri_component("a b&c=d?é"), "a%20b%26c%3Dd%3F%C3%A9");
        assert_eq!(encode_uri_component("-_.!~*'()Az09"), "-_.!~*'()Az09");
        assert_eq!(encode_uri_component("2026-01-01T00:00:00.000Z"), "2026-01-01T00%3A00%3A00.000Z");
    }

    #[test]
    fn a_typed_server_becomes_an_origin_or_a_readable_error() {
        assert_eq!(
            parse_server_url(" https://notes.example/api/x?y "),
            Ok("https://notes.example".to_owned())
        );
        assert_eq!(parse_server_url("http://10.0.0.2:8080/"), Ok("http://10.0.0.2:8080".to_owned()));
        assert_eq!(parse_server_url("ftp://notes.example"), Err("use an http:// or https:// address."));
        assert_eq!(
            parse_server_url("notes.example"),
            Err("enter a full address, e.g. https://api.example.com")
        );
        assert_eq!(parse_server_url(""), Err("enter a full address, e.g. https://api.example.com"));
    }

    #[test]
    fn only_a_401_reads_as_a_rejected_token() {
        assert!(ApiError::TokenRejected { url: "u".into() }.is_token_rejected());
        assert!(
            ApiError::Api { status: 403, code: "UNAUTHORIZED".into(), message: "m".into() }
                .is_token_rejected()
        );
        assert!(ApiError::Status { status: 401, url: "u".into(), body: String::new() }.is_token_rejected());
        assert!(!ApiError::Status { status: 500, url: "u".into(), body: String::new() }.is_token_rejected());
        assert!(!ApiError::Network { url: "u".into(), message: "offline".into() }.is_token_rejected());
    }
}
