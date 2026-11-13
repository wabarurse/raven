//! Which server the app talks to — the order of `shared/ui/src/lib/apiUrl.ts`, with the saved
//! setting in front: `twozero.server` → `RAVEN_API_URL` → the local backend when `IS_DEV=true`
//! → production. The two constants are copies; the drift test below reads the TypeScript.

use url::Url;

/// The production API. Copied from `shared/ui/src/lib/apiUrl.ts`.
pub const PROD_API_URL: &str = "https://twozero-api.wq0x2e82a.com";
/// The local dev backend (`make dev-backend` / the `IS_DEV` stack). Copied from the same file.
pub const LOCAL_API_URL: &str = "http://localhost:8080";

fn is_loopback(url: &Url) -> bool {
    matches!(url.scheme(), "http" | "https")
        && matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"))
}

/// True for a `localhost` / `127.0.0.1` / `[::1]` http(s) URL. Anything unparsable is not loopback.
pub fn is_loopback_url(url: &str) -> bool {
    Url::parse(url).is_ok_and(|url| is_loopback(&url))
}

/// A loopback origin, or the local backend when `requested` is anything else. A copy of
/// `loopback_origin` in `desktop/src-tauri/src/lib.rs`: a test run can be pointed at a fake API
/// on this machine and nowhere else.
pub fn loopback_origin(requested: &str) -> String {
    match Url::parse(requested) {
        Ok(url) if is_loopback(&url) => url.origin().ascii_serialization(),
        _ => LOCAL_API_URL.to_owned(),
    }
}

/// First match wins. `test_api_url` (`RAVEN_TEST_API_URL`) pins a headless or self-test run to
/// loopback before anything else is considered.
pub fn resolve_api_url(
    test_api_url: Option<&str>,
    saved: Option<&str>,
    env_api_url: Option<&str>,
    is_dev: bool,
) -> String {
    let given =
        |value: Option<&str>| value.map(str::trim).filter(|value| !value.is_empty()).map(str::to_owned);
    if let Some(pinned) = given(test_api_url) {
        return loopback_origin(&pinned);
    }
    given(saved)
        .or_else(|| given(env_api_url))
        .unwrap_or_else(|| (if is_dev { LOCAL_API_URL } else { PROD_API_URL }).to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_copied_constants_still_match_their_sources() {
        let api_url = include_str!("../../../../shared/ui/src/lib/apiUrl.ts");
        assert!(
            api_url.contains(&format!("export const PROD_API_URL = '{PROD_API_URL}'")),
            "PROD_API_URL drifted"
        );
        assert!(
            api_url.contains(&format!("export const LOCAL_API_URL = '{LOCAL_API_URL}'")),
            "LOCAL_API_URL drifted"
        );

        // The loopback rule is the desktop's, hosts and fallback included.
        let desktop = include_str!("../../../../desktop/src-tauri/src/lib.rs");
        assert!(
            desktop.contains(r#"matches!(url.scheme(), "http" | "https") && matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"))"#),
            "the desktop's loopback_origin changed; update server.rs to match"
        );
        assert!(
            desktop.contains(r#"_ => "http://localhost:8080".into()"#),
            "the desktop's loopback fallback changed"
        );
    }

    /// The cases of the desktop's own `loopback_origin` test.
    #[test]
    fn only_loopback_origins_survive() {
        assert_eq!(loopback_origin("http://127.0.0.1:4321"), "http://127.0.0.1:4321");
        assert_eq!(loopback_origin("http://localhost:9999/api/x?y=1"), "http://localhost:9999");
        assert_eq!(loopback_origin("http://[::1]:7000"), "http://[::1]:7000");
        assert_eq!(loopback_origin("https://example.com"), LOCAL_API_URL);
        assert_eq!(loopback_origin("http://localhost.evil.com"), LOCAL_API_URL);
        assert_eq!(loopback_origin("file:///etc/passwd"), LOCAL_API_URL);
        assert_eq!(loopback_origin("not a url"), LOCAL_API_URL);
        assert!(is_loopback_url("http://localhost:8080/health"));
        assert!(!is_loopback_url(PROD_API_URL));
        assert!(!is_loopback_url("http://127.0.0.1.example.com"));
        assert!(!is_loopback_url(""));
    }

    #[test]
    fn the_server_resolves_in_the_documented_order() {
        assert_eq!(resolve_api_url(None, None, None, false), PROD_API_URL);
        assert_eq!(resolve_api_url(None, None, None, true), LOCAL_API_URL);
        assert_eq!(resolve_api_url(None, None, Some("http://10.0.0.2:8080"), true), "http://10.0.0.2:8080");
        assert_eq!(
            resolve_api_url(None, Some(" https://notes.example "), Some("http://10.0.0.2:8080"), false),
            "https://notes.example"
        );
        assert_eq!(resolve_api_url(None, Some("  "), None, false), PROD_API_URL);
        // A pinned test server wins over everything and can only be loopback.
        assert_eq!(
            resolve_api_url(Some("http://127.0.0.1:4321"), Some("https://notes.example"), None, false),
            "http://127.0.0.1:4321"
        );
        assert_eq!(resolve_api_url(Some(PROD_API_URL), Some(PROD_API_URL), None, false), LOCAL_API_URL);
    }
}
