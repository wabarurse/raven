//! App links in notes — a port of `shared/notesEngine/src/appLinks.ts` (WAB-231, WAB-217): one
//! registry for the apps the editor badges (Notion, Slack, Linear, GitHub). A pasted URL of one
//! of them becomes `[<label>](url)`, where the label is the most useful short text the URL alone
//! gives: the page title for Notion, `owner/repo#41` for GitHub, `WAB-217` for Linear,
//! `#C024BE91L` for a Slack channel, otherwise the app name. Every other URL stays a plain link.
//!
//! The CodeMirror paste handler is not ported: the terminal editor's own paste calls
//! [`match_app_link`] and [`format_app_link`] (plan §6 P5).

use url::Url;

use crate::text::{collapse_js_space, decode_uri_component, is_js_space, js_trim};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AppLinkId {
    Notion,
    Slack,
    Linear,
    Github,
}

impl AppLinkId {
    /// The registry id — the badge's `data-app`.
    pub fn as_str(self) -> &'static str {
        match self {
            AppLinkId::Notion => "notion",
            AppLinkId::Slack => "slack",
            AppLinkId::Linear => "linear",
            AppLinkId::Github => "github",
        }
    }

    /// Human name, also the default label.
    pub fn name(self) -> &'static str {
        match self {
            AppLinkId::Notion => "Notion",
            AppLinkId::Slack => "Slack",
            AppLinkId::Linear => "Linear",
            AppLinkId::Github => "GitHub",
        }
    }
}

/// The registry, in the order the apps are tried.
pub const APP_LINKS: [AppLinkId; 4] =
    [AppLinkId::Notion, AppLinkId::Slack, AppLinkId::Linear, AppLinkId::Github];

/// Linear only: what the title lookup needs.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinearIssue {
    /// Workspace URL key: the `linear.app/<workspace>/…` segment (empty for a short link).
    pub workspace: String,
    /// Upper-cased issue identifier, e.g. `WAB-217`.
    pub identifier: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppLinkMatch {
    pub app: AppLinkId,
    /// Link text written on paste / shown for a bare URL.
    pub label: String,
    /// The URL exactly as given (trimmed).
    pub url: String,
    /// Sub-flavour of the app, e.g. GitHub's `pull` / `issue` / `commit`.
    pub kind: Option<&'static str>,
    pub linear: Option<LinearIssue>,
}

/// What one app's matcher returns: everything but the app and the URL.
struct Matched {
    label: String,
    kind: Option<&'static str>,
    linear: Option<LinearIssue>,
}

impl Matched {
    fn label(label: impl Into<String>) -> Option<Self> {
        Some(Self { label: label.into(), kind: None, linear: None })
    }
}

/// `host` is exactly `domain` or a subdomain of it.
fn host_is(host: &str, domains: &[&str]) -> bool {
    domains
        .iter()
        .any(|domain| host.strip_suffix(domain).is_some_and(|rest| rest.is_empty() || rest.ends_with('.')))
}

/// `[A-Za-z][A-Za-z0-9]*-\d+`, whole string.
fn is_linear_issue(id: &str) -> bool {
    let Some((team, number)) = id.split_once('-') else {
        return false;
    };
    team.starts_with(|c: char| c.is_ascii_alphabetic())
        && team.bytes().all(|b| b.is_ascii_alphanumeric())
        && !number.is_empty()
        && number.bytes().all(|b| b.is_ascii_digit())
}

/// A Notion page URL ends in `<Title-words>-<32 hex>` (or the bare id); the words are the page
/// title as it was when the link was copied.
fn notion_title(slug: &str) -> Option<String> {
    let split = slug.len().checked_sub(32)?;
    if !slug.is_char_boundary(split) || !slug[split..].bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let words = match &slug[..split] {
        "" => "",
        before => before.strip_suffix('-')?,
    };
    let title = decode_uri_component(words).unwrap_or_else(|| words.to_string());
    let spaced: String = collapse_runs(&title, |c| c == '-' || c == '_');
    let title = collapse_js_space(&spaced);
    let title = js_trim(&title);
    (!title.is_empty()).then(|| title.to_string())
}

/// Every run of matching characters becomes one space.
fn collapse_runs(text: &str, matches: impl Fn(char) -> bool) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_run = false;
    for c in text.chars() {
        if matches(c) {
            if !in_run {
                out.push(' ');
            }
            in_run = true;
        } else {
            out.push(c);
            in_run = false;
        }
    }
    out
}

/// `[CDG][A-Z0-9]{6,}`, either case, whole string.
fn is_slack_channel(id: &str) -> bool {
    let bytes = id.as_bytes();
    bytes.len() >= 7
        && matches!(bytes[0].to_ascii_uppercase(), b'C' | b'D' | b'G')
        && bytes[1..].iter().all(u8::is_ascii_alphanumeric)
}

fn notion(host: &str, parts: &[&str]) -> Option<Matched> {
    // Workspaces moved from notion.so to app.notion.com; old links still redirect. notion.site =
    // published pages.
    if !host_is(host, &["notion.com", "notion.so", "notion.site"]) {
        return None;
    }
    // The page slug is the last segment.
    let slug = parts.last()?;
    Matched::label(notion_title(slug).unwrap_or_else(|| "Notion".to_string()))
}

fn slack(host: &str, parts: &[&str]) -> Option<Matched> {
    if !host.ends_with(".slack.com")
        || matches!(host, "api.slack.com" | "slack-files.slack.com" | "status.slack.com" | "a.slack.com")
    {
        return None;
    }
    let part = |at: usize| parts.get(at).copied().unwrap_or("");
    if host == "app.slack.com" {
        // app.slack.com/client/T…/C…
        if part(0) != "client" || part(1).is_empty() {
            return None;
        }
        return Matched::label(if is_slack_channel(part(2)) {
            format!("#{}", part(2))
        } else {
            "Slack".to_string()
        });
    }
    // <team>.slack.com/archives/C…/p<ts>  ·  /docs/T…/F… and /canvas/C… (canvases)
    match part(0) {
        "archives" if !part(1).is_empty() => Matched::label(format!("#{}", part(1))),
        "docs" | "canvas" if !part(1).is_empty() => Matched::label("Slack"),
        _ => None,
    }
}

fn linear(host: &str, parts: &[&str]) -> Option<Matched> {
    if host != "linear.app" {
        return None;
    }
    // linear.app/<workspace>/issue/<ID>[/<slug>]  ·  short: linear.app/issue/<ID>
    let at = if parts.first() == Some(&"issue") {
        0
    } else if parts.get(1) == Some(&"issue") {
        1
    } else {
        return None;
    };
    let workspace = if at == 1 { parts[0] } else { "" };
    let id = parts.get(at + 1).filter(|id| is_linear_issue(id))?;
    let valid = |workspace: &str| {
        workspace.starts_with(|c: char| c.is_ascii_alphanumeric())
            && workspace.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    };
    if !workspace.is_empty() && !valid(workspace) {
        return None;
    }
    let identifier = id.to_ascii_uppercase();
    Some(Matched {
        label: identifier.clone(),
        kind: None,
        linear: Some(LinearIssue { workspace: workspace.to_string(), identifier }),
    })
}

fn github(host: &str, parts: &[&str]) -> Option<Matched> {
    if host != "github.com" {
        return None;
    }
    let (owner, repo) = (parts.first()?, parts.get(1)?);
    if owner.starts_with('-') {
        return None;
    }
    let slug = format!("{owner}/{}", repo.strip_suffix(".git").unwrap_or(repo));
    let area = parts.get(2).copied().unwrap_or("");
    let reference = parts.get(3).copied().unwrap_or("");
    if matches!(area, "pull" | "issues" | "discussions")
        && !reference.is_empty()
        && reference.bytes().all(|b| b.is_ascii_digit())
    {
        return Some(Matched {
            label: format!("{slug}#{reference}"),
            kind: Some(if area == "pull" { "pull" } else { "issue" }),
            linear: None,
        });
    }
    if area == "commit"
        && (7..=40).contains(&reference.len())
        && reference.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Some(Matched {
            label: format!("{slug}@{}", &reference[..7]),
            kind: Some("commit"),
            linear: None,
        });
    }
    Matched::label(slug)
}

/// A single http(s) URL of a registered app → its match, else `None`.
pub fn match_app_link(raw: &str) -> Option<AppLinkMatch> {
    let text = js_trim(raw);
    let scheme =
        |prefix: &str| text.get(..prefix.len()).is_some_and(|start| start.eq_ignore_ascii_case(prefix));
    if text.is_empty() || text.contains(is_js_space) || !(scheme("http://") || scheme("https://")) {
        return None;
    }
    let mut url = Url::parse(text).ok()?;
    // Hosts compare lower-case and without a leading `www.`; a host the URL refuses stays as it was.
    let hostname = url.host_str()?.to_lowercase();
    if let Some(bare) = hostname.strip_prefix("www.") {
        let _ = url.set_host(Some(bare));
    }
    // `url.host`: the hostname, and the port when it is not the scheme's own.
    let host = match (url.host_str()?, url.port()) {
        (name, Some(port)) => format!("{name}:{port}"),
        (name, None) => name.to_string(),
    };
    let parts: Vec<&str> = url.path().split('/').filter(|part| !part.is_empty()).collect();
    APP_LINKS.into_iter().find_map(|app| {
        let matched = match app {
            AppLinkId::Notion => notion(&host, &parts),
            AppLinkId::Slack => slack(&host, &parts),
            AppLinkId::Linear => linear(&host, &parts),
            AppLinkId::Github => github(&host, &parts),
        }?;
        Some(AppLinkMatch {
            app,
            label: matched.label,
            url: text.to_string(),
            kind: matched.kind,
            linear: matched.linear,
        })
    })
}

/// White space collapsed, trimmed, brackets escaped.
fn clean(text: Option<&str>) -> String {
    let collapsed = collapse_js_space(text.unwrap_or(""));
    let mut out = String::with_capacity(collapsed.len());
    for c in js_trim(&collapsed).chars() {
        if c == '[' || c == ']' {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// `[label](url)`, or `[text](url)` with brackets escaped.
pub fn format_app_link(link: &AppLinkMatch, text: Option<&str>) -> String {
    let clean = clean(text);
    format!("[{}]({})", if clean.is_empty() { &link.label } else { &clean }, link.url)
}

/// What the Linear title lookup is asked for.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinearIssueRef {
    pub workspace: String,
    pub identifier: String,
    /// The URL exactly as pasted.
    pub url: String,
}

/// `https://linear.app/<ws>/issue/<ID>[/<slug>][?…][#…]` → its parts, else `None`.
pub fn parse_linear_issue_url(raw: &str) -> Option<LinearIssueRef> {
    let link = match_app_link(raw)?;
    let issue = link.linear?;
    Some(LinearIssueRef { workspace: issue.workspace, identifier: issue.identifier, url: link.url })
}

/// `[WAB-217](url)` or, with a title, `[WAB-217: title](url)`.
pub fn format_linear_issue_link(issue: &LinearIssueRef, title: Option<&str>) -> String {
    let clean = clean(title);
    if clean.is_empty() {
        format!("[{}]({})", issue.identifier, issue.url)
    } else {
        format!("[{}: {clean}]({})", issue.identifier, issue.url)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../../tui/golden/expected/appLinks.json")).expect("golden parses")
    }

    fn linear_json(issue: &LinearIssueRef) -> Value {
        json!({ "workspace": issue.workspace, "identifier": issue.identifier, "url": issue.url })
    }

    #[test]
    fn the_registry_matches_the_typescript() {
        let registry: Vec<Value> =
            APP_LINKS.iter().map(|app| json!({ "id": app.as_str(), "name": app.name() })).collect();
        assert_eq!(json!(registry), golden()["registry"]);
    }

    #[test]
    fn matches_match_the_typescript() {
        let golden = golden();
        let cases = golden["match"].as_array().expect("match");
        assert!(cases.len() >= 200);
        for case in cases {
            let raw = case["raw"].as_str().expect("raw");
            let found = match_app_link(raw);
            let dumped = found.as_ref().map(|m| {
                json!({ "app": m.app.as_str(), "label": m.label, "url": m.url, "kind": m.kind,
                        "linear": m.linear.as_ref().map(|l| json!({ "workspace": l.workspace, "identifier": l.identifier })) })
            });
            assert_eq!(json!(dumped), case["match"], "{raw:?}");
            assert_eq!(
                json!(found.as_ref().map(|m| format_app_link(m, None))),
                case["link"],
                "{raw:?}: link"
            );
            assert_eq!(
                json!(parse_linear_issue_url(raw).as_ref().map(linear_json)),
                case["linear"],
                "{raw:?}: linear"
            );
        }
    }

    #[test]
    fn formatting_matches_the_typescript() {
        let golden = golden();
        let cases = golden["format"].as_array().expect("format");
        assert!(cases.len() >= 44);
        for case in cases {
            let url = case["url"].as_str().expect("url");
            let text = case["text"].as_str();
            let link = match_app_link(url).expect("an app link");
            assert_eq!(json!(format_app_link(&link, text)), case["link"], "{url} with {text:?}");
            let linear = parse_linear_issue_url(url).map(|issue| format_linear_issue_link(&issue, text));
            assert_eq!(json!(linear), case["linear"], "{url} with {text:?}: linear");
        }
    }
}
