//! WAB-179: the `twozero://` custom URL scheme — port of the Electron
//! `deepLink.ts`. The Google OAuth callback page hands the user back with
//! `twozero://connected/google`; macOS delivers it through the deep-link
//! plugin, Windows/Linux start a second process whose argv the single-instance
//! plugin forwards. Both end up in these pure helpers.

use serde::Serialize;

pub const SCHEME: &str = "twozero";

/// A parsed, recognised deep link. Unknown hosts/paths parse to `None`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum DeepLink {
    Connected { application: String },
}

/// True when `arg` looks like one of our URLs (`twozero://…`).
pub fn is_deep_link_url(arg: &str) -> bool {
    arg.to_ascii_lowercase().starts_with(&format!("{SCHEME}://"))
}

/// `twozero://connected/google` → `Connected { application: "google" }`.
pub fn parse(url: &str) -> Option<DeepLink> {
    let url = url.trim();
    if !is_deep_link_url(url) {
        return None;
    }
    let rest = &url[SCHEME.len() + 3..];
    let rest = rest.split(['?', '#']).next().unwrap_or("");
    let (host, path) = rest.split_once('/').unwrap_or((rest, ""));
    if host.to_ascii_lowercase() != "connected" {
        return None;
    }
    let first = path.trim_end_matches('/').split('/').next().unwrap_or("");
    let application = percent_encoding::percent_decode_str(first).decode_utf8_lossy().to_lowercase();
    (!application.is_empty()).then_some(DeepLink::Connected { application })
}

/// The deep-link URL in a process argv (cold start or a forwarded second
/// instance). The OS appends it last, so scan from the end.
pub fn find_arg<S: AsRef<str>>(argv: &[S]) -> Option<String> {
    argv.iter().rev().map(AsRef::as_ref).find(|a| is_deep_link_url(a)).map(str::to_string)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn google() -> Option<DeepLink> {
        Some(DeepLink::Connected { application: "google".into() })
    }

    #[test]
    fn parses_the_google_connected_link() {
        assert_eq!(parse("twozero://connected/google"), google());
    }

    #[test]
    fn tolerates_case_trailing_slashes_whitespace_and_queries() {
        assert_eq!(parse(" TwoZero://Connected/Google/ "), google());
        assert_eq!(parse("twozero://connected/google?x=1#y"), google());
    }

    #[test]
    fn rejects_other_schemes_hosts_and_empty_paths() {
        for url in ["https://connected/google", "twozero://something/google", "twozero://connected", "twozero://connected/", ""] {
            assert_eq!(parse(url), None, "{url}");
        }
    }

    #[test]
    fn finds_the_url_in_argv() {
        assert_eq!(find_arg(&["/usr/bin/twozero", "--flag", "twozero://connected/google"]).as_deref(), Some("twozero://connected/google"));
        assert_eq!(find_arg(&["/usr/bin/twozero", ".", "https://example.com"]), None);
        assert_eq!(find_arg::<&str>(&[]), None);
    }

    #[test]
    fn only_matches_our_scheme() {
        assert!(is_deep_link_url("twozero://x"));
        assert!(is_deep_link_url("TWOZERO://x"));
        assert!(!is_deep_link_url("twozero-blob://local/a"));
    }

    #[test]
    fn serializes_like_the_electron_bridge() {
        assert_eq!(serde_json::to_value(google().unwrap()).unwrap(), serde_json::json!({ "kind": "connected", "application": "google" }));
    }
}
