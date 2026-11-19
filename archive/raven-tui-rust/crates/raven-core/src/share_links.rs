//! "Open in browser" and "Copy link" — a port of `shared/ui/src/lib/shareLinks.ts`. A note's
//! read-only web page is its id on the API's public origin; the graph page shows shapes only;
//! a subgraph link is the local graph around one published note. The paths and the wording are
//! the whole contract with the server (`NotePath` / `GraphPath` in `backend/internal/share`).
//!
//! The door to the system browser and the clipboard is the caller's: each action takes it as a
//! closure, the way the TypeScript takes the platform bridge, and answers with the toast to show.

pub fn share_note_path(id: &str) -> String {
    format!("/share/note/{id}")
}

pub const SHARE_GRAPH_PATH: &str = "/share/graph";

pub fn share_subgraph_path(id: &str) -> String {
    format!("{SHARE_GRAPH_PATH}/{id}")
}

/// The base without its trailing slashes.
fn origin(base: &str) -> &str {
    base.trim_end_matches('/')
}

pub fn share_note_url(id: &str, base: &str) -> String {
    format!("{}{}", origin(base), share_note_path(id))
}

pub fn share_graph_url(base: &str) -> String {
    format!("{}{SHARE_GRAPH_PATH}", origin(base))
}

pub fn share_subgraph_url(id: &str, base: &str) -> String {
    format!("{}{}", origin(base), share_subgraph_path(id))
}

pub const LINK_OPEN_FAILED: &str = "could not open the link";
/// Shown instead of opening a note that has not been published.
pub const NOTE_NOT_PUBLIC: &str = "this note is private. make it public to open its web page.";
/// Shown instead of copying a subgraph link for a note that has not been published.
pub const SUBGRAPH_NOT_PUBLIC: &str = "this note is private. make it public to share its graph.";
pub const LINK_COPIED: &str = "link copied";
pub const LINK_COPY_FAILED: &str = "could not copy the link";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToastKind {
    Success,
    Error,
}

impl ToastKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ToastKind::Success => "success",
            ToastKind::Error => "error",
        }
    }
}

/// What an action tells the user, if anything.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Toast {
    pub kind: ToastKind,
    pub message: &'static str,
}

const fn error(message: &'static str) -> Option<Toast> {
    Some(Toast { kind: ToastKind::Error, message })
}

fn open_url<E>(url: &str, open: impl FnOnce(&str) -> Result<(), E>) -> Option<Toast> {
    match open(url) {
        Ok(()) => None,
        Err(_) => error(LINK_OPEN_FAILED),
    }
}

/// Opens a note's read-only web page. A private note has no page — the server answers 404 — so
/// say so instead of opening a dead tab.
pub fn open_note_link<E>(
    id: &str,
    is_public: bool,
    base: &str,
    open: impl FnOnce(&str) -> Result<(), E>,
) -> Option<Toast> {
    if !is_public {
        return error(NOTE_NOT_PUBLIC);
    }
    open_url(&share_note_url(id, base), open)
}

/// Opens the graph page. Every note name is hidden there.
pub fn open_graph_link<E>(base: &str, open: impl FnOnce(&str) -> Result<(), E>) -> Option<Toast> {
    open_url(&share_graph_url(base), open)
}

/// "Copy link" on a graph node: the link to the note's local-graph web page goes on the
/// clipboard. A private note has no page, so say so instead of copying a dead link.
pub fn copy_subgraph_link<E>(
    id: &str,
    is_public: bool,
    base: &str,
    copy: impl FnOnce(&str) -> Result<(), E>,
) -> Option<Toast> {
    if !is_public {
        return error(SUBGRAPH_NOT_PUBLIC);
    }
    match copy(&share_subgraph_url(id, base)) {
        Ok(()) => Some(Toast { kind: ToastKind::Success, message: LINK_COPIED }),
        Err(_) => error(LINK_COPY_FAILED),
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../../tui/golden/expected/shareLinks.json")).expect("golden parses")
    }

    #[test]
    fn paths_urls_and_wording_match_the_typescript() {
        let golden = golden();
        assert_eq!(
            json!({ "LINK_OPEN_FAILED": LINK_OPEN_FAILED, "NOTE_NOT_PUBLIC": NOTE_NOT_PUBLIC,
                    "SUBGRAPH_NOT_PUBLIC": SUBGRAPH_NOT_PUBLIC, "LINK_COPIED": LINK_COPIED,
                    "LINK_COPY_FAILED": LINK_COPY_FAILED }),
            golden["messages"]
        );
        assert_eq!(json!(SHARE_GRAPH_PATH), golden["graphPath"]);
        let paths = golden["paths"].as_array().expect("paths");
        assert!(paths.len() >= 7);
        for case in paths {
            let id = case["id"].as_str().expect("id");
            assert_eq!(json!(share_note_path(id)), case["note"]);
            assert_eq!(json!(share_subgraph_path(id)), case["subgraph"]);
        }
        let urls = golden["urls"].as_array().expect("urls");
        assert!(urls.len() >= 10);
        for case in urls {
            let base = case["base"].as_str().expect("base");
            assert_eq!(json!(share_graph_url(base)), case["graph"], "graph under {base:?}");
            for each in case["ids"].as_array().expect("ids") {
                let id = each["id"].as_str().expect("id");
                assert_eq!(json!(share_note_url(id, base)), each["note"], "{id:?} under {base:?}");
                assert_eq!(json!(share_subgraph_url(id, base)), each["subgraph"], "{id:?} under {base:?}");
            }
        }
    }

    #[test]
    fn actions_match_the_typescript() {
        let golden = golden();
        let actions = golden["actions"].as_array().expect("actions");
        assert!(actions.len() >= 18);
        for case in actions {
            let base = case["base"].as_str().expect("base");
            let fails = case["bridgeFails"].as_bool().expect("bridgeFails");
            let note = (
                case["note"]["id"].as_str().unwrap_or(""),
                case["note"]["isPublic"].as_bool().unwrap_or(false),
            );
            let mut seen: Vec<String> = Vec::new();
            let door = |url: &str| {
                if fails {
                    return Err(());
                }
                seen.push(url.to_string());
                Ok(())
            };
            let action = case["action"].as_str().expect("action");
            let toast = match action {
                "openNote" => open_note_link(note.0, note.1, base, door),
                "copySubgraph" => copy_subgraph_link(note.0, note.1, base, door),
                "openGraph" => open_graph_link(base, door),
                other => panic!("unknown action {other}"),
            };
            let (opened, copied) =
                if action == "copySubgraph" { (Vec::new(), seen) } else { (seen, Vec::new()) };
            let toasts: Vec<Value> = toast
                .iter()
                .map(|toast| json!({ "kind": toast.kind.as_str(), "message": toast.message }))
                .collect();
            let context = format!("{action} {} fails={fails}", case["note"]);
            assert_eq!(json!(opened), case["opened"], "{context}: opened");
            assert_eq!(json!(copied), case["copied"], "{context}: copied");
            assert_eq!(json!(toasts), case["toasts"], "{context}: toasts");
        }
    }
}
