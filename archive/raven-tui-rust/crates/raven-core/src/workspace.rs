//! Tabs and history — a port of `shared/notesEngine/src/workspace.ts`. One tab strip for every
//! kind of item: a note tab is its bare id (so stored workspaces keep working), a handwritten
//! note is `hnote:<id>` and the graph is the single `graph` tab. The functions are id-agnostic
//! and never mutate: each returns the next workspace, as the TypeScript does.

use serde::Serialize;
use serde_json::Value;

/// What `JSON.stringify(workspace)` writes and `parse_workspace` reads back: the desktop's
/// `notes.workspace` blob, field for field.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct Workspace {
    pub tabs: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active: Option<String>,
    pub back: Vec<String>,
    pub forward: Vec<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Direction {
    Back,
    Forward,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Side {
    Before,
    After,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TabKind {
    Note,
    Hnote,
    Graph,
}

impl TabKind {
    pub fn as_str(self) -> &'static str {
        match self {
            TabKind::Note => "note",
            TabKind::Hnote => "hnote",
            TabKind::Graph => "graph",
        }
    }
}

pub const GRAPH_TAB: &str = "graph";
const HNOTE_PREFIX: &str = "hnote:";
/// History is capped where the desktop caps it.
const HISTORY: usize = 100;

pub fn empty_workspace() -> Workspace {
    Workspace::default()
}

/// The active tab, when there is one. JavaScript's truthiness: an empty id counts as none.
fn active(workspace: &Workspace) -> Option<&String> {
    workspace.active.as_ref().filter(|id| !id.is_empty())
}

fn with_tab(tabs: &[String], id: &str) -> Vec<String> {
    let mut tabs = tabs.to_vec();
    if !tabs.iter().any(|tab| tab == id) {
        tabs.push(id.to_string());
    }
    tabs
}

pub fn open_note(workspace: &Workspace, id: &str) -> Workspace {
    if workspace.active.as_deref() == Some(id) {
        return workspace.clone();
    }
    let mut back = workspace.back.clone();
    if let Some(current) = active(workspace) {
        back.push(current.clone());
        let extra = back.len().saturating_sub(HISTORY);
        back.drain(..extra);
    }
    Workspace { tabs: with_tab(&workspace.tabs, id), active: Some(id.to_string()), back, forward: Vec::new() }
}

pub fn travel_note(workspace: &Workspace, direction: Direction) -> Workspace {
    let (origin, other) = match direction {
        Direction::Back => (&workspace.back, &workspace.forward),
        Direction::Forward => (&workspace.forward, &workspace.back),
    };
    let Some(id) = origin.last().filter(|id| !id.is_empty()) else {
        return workspace.clone();
    };
    let origin_left = origin[..origin.len() - 1].to_vec();
    let mut other_grown = other.clone();
    if let Some(current) = active(workspace) {
        other_grown.push(current.clone());
    }
    let (back, forward) = match direction {
        Direction::Back => (origin_left, other_grown),
        Direction::Forward => (other_grown, origin_left),
    };
    Workspace { tabs: with_tab(&workspace.tabs, id), active: Some(id.clone()), back, forward }
}

pub fn close_note(workspace: &Workspace, id: &str) -> Workspace {
    let keep = |list: &[String]| list.iter().filter(|tab| *tab != id).cloned().collect::<Vec<_>>();
    let tabs = keep(&workspace.tabs);
    let active =
        if workspace.active.as_deref() == Some(id) { tabs.last().cloned() } else { workspace.active.clone() };
    Workspace { tabs, active, back: keep(&workspace.back), forward: keep(&workspace.forward) }
}

/// Reads a stored workspace. Anything that is not the expected shape is an empty workspace;
/// non-string entries are dropped and repeated tabs collapse to their first place.
pub fn parse_workspace(raw: Option<&str>) -> Workspace {
    let Ok(value) = serde_json::from_str::<Value>(raw.unwrap_or("null")) else {
        return empty_workspace();
    };
    let Some(tabs) = value.get("tabs").and_then(Value::as_array) else {
        return empty_workspace();
    };
    let strings =
        |list: &[Value]| list.iter().filter_map(Value::as_str).map(str::to_string).collect::<Vec<_>>();
    let mut unique: Vec<String> = Vec::new();
    for tab in strings(tabs) {
        if !unique.contains(&tab) {
            unique.push(tab);
        }
    }
    let list =
        |key: &str| value.get(key).and_then(Value::as_array).map(|list| strings(list)).unwrap_or_default();
    Workspace {
        tabs: unique,
        active: value.get("active").and_then(Value::as_str).map(str::to_string),
        back: list("back"),
        forward: list("forward"),
    }
}

/// Move tab `id` next to tab `target` (a tab dropped onto another tab). Unknown ids leave the
/// workspace untouched.
pub fn reorder_tab(workspace: &Workspace, id: &str, target: &str, side: Side) -> Workspace {
    let has = |tab: &str| workspace.tabs.iter().any(|t| t == tab);
    if id == target || !has(id) || !has(target) {
        return workspace.clone();
    }
    let mut tabs: Vec<String> = workspace.tabs.iter().filter(|tab| *tab != id).cloned().collect();
    let at = tabs.iter().position(|tab| tab == target).unwrap_or(tabs.len());
    tabs.insert(at + usize::from(side == Side::After), id.to_string());
    Workspace { tabs, ..workspace.clone() }
}

/// Drop tab `id` onto the editor: it opens in the split pane. Dragging the active tab there
/// hands the main pane to the note already split (a swap) or to the nearest tab, so both panes
/// stay distinct.
pub fn split_from_tab(workspace: &Workspace, id: &str, split: Option<&str>) -> (Workspace, Option<String>) {
    let unchanged = || (workspace.clone(), split.map(str::to_string));
    let Some(at) = workspace.tabs.iter().position(|tab| tab == id) else {
        return unchanged();
    };
    if workspace.tabs.len() < 2 || split == Some(id) {
        return unchanged();
    }
    if workspace.active.as_deref() != Some(id) {
        return (workspace.clone(), Some(id.to_string()));
    }
    let swap = split.filter(|split| !split.is_empty() && workspace.tabs.iter().any(|tab| tab == split));
    let next = match swap {
        Some(split) => split,
        None if at > 0 => &workspace.tabs[at - 1],
        None => &workspace.tabs[at + 1],
    };
    (open_note(workspace, next), Some(id.to_string()))
}

pub fn hnote_tab(id: &str) -> String {
    format!("{HNOTE_PREFIX}{id}")
}

pub fn tab_kind(id: &str) -> TabKind {
    if id == GRAPH_TAB {
        TabKind::Graph
    } else if id.starts_with(HNOTE_PREFIX) {
        TabKind::Hnote
    } else {
        TabKind::Note
    }
}

/// The entity behind a tab: the note or handwritten-note id; `graph` for the graph.
pub fn tab_entity_id(id: &str) -> &str {
    id.strip_prefix(HNOTE_PREFIX).unwrap_or(id)
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../../tui/golden/expected/workspace.json")).expect("golden parses")
    }

    /// The shape the generator writes: `active` is null when there is none.
    fn dump(workspace: &Workspace) -> Value {
        json!({ "tabs": workspace.tabs, "active": workspace.active, "back": workspace.back, "forward": workspace.forward })
    }

    #[test]
    fn scripts_match_the_typescript() {
        let golden = golden();
        let scripts = golden["scripts"].as_array().expect("scripts");
        let mut steps = 0;
        for script in scripts {
            let name = script["name"].as_str().expect("name");
            let mut workspace = parse_workspace(script["start"].as_str());
            assert_eq!(dump(&workspace), script["started"], "{name}: start");
            let mut split: Option<String> = None;
            for step in script["steps"].as_array().expect("steps") {
                let action: Vec<&str> = step["action"]
                    .as_array()
                    .expect("action")
                    .iter()
                    .map(|part| part.as_str().unwrap())
                    .collect();
                workspace = match action[..] {
                    ["open", id] => open_note(&workspace, id),
                    ["back"] => travel_note(&workspace, Direction::Back),
                    ["forward"] => travel_note(&workspace, Direction::Forward),
                    ["close", id] => close_note(&workspace, id),
                    ["reorder", id, target] => reorder_tab(&workspace, id, target, Side::Before),
                    ["reorder", id, target, "before"] => reorder_tab(&workspace, id, target, Side::Before),
                    ["reorder", id, target, "after"] => reorder_tab(&workspace, id, target, Side::After),
                    ["split", id] => {
                        let (next, pane) = split_from_tab(&workspace, id, split.as_deref());
                        split = pane;
                        next
                    }
                    ["unsplit"] => {
                        split = None;
                        workspace
                    }
                    _ => panic!("{name}: unknown action {action:?}"),
                };
                assert_eq!(dump(&workspace), step["workspace"], "{name}: after {action:?}");
                assert_eq!(json!(split), step["split"], "{name}: split after {action:?}");
                // What the app stores must read back as the same workspace, as in the desktop.
                let stored = serde_json::to_string(&workspace).expect("serializes");
                assert_eq!(
                    serde_json::from_str::<Value>(&stored).unwrap(),
                    step["stored"],
                    "{name}: stored form"
                );
                steps += 1;
            }
        }
        assert!(scripts.len() >= 12 && steps >= 80, "{} scripts, {steps} steps", scripts.len());
    }

    #[test]
    fn stored_workspaces_parse_like_the_typescript() {
        let golden = golden();
        let cases = golden["parse"].as_array().expect("parse cases");
        assert!(cases.len() >= 20, "{} parse cases", cases.len());
        for case in cases {
            let got = parse_workspace(case["raw"].as_str());
            assert_eq!(dump(&got), case["result"], "{}", case["raw"]);
        }
    }

    #[test]
    fn tab_ids_match_the_typescript() {
        let golden = golden();
        assert_eq!(golden["graphTab"], GRAPH_TAB);
        let cases = golden["tabs"].as_array().expect("tab cases");
        assert!(cases.len() >= 8);
        for case in cases {
            let id = case["id"].as_str().unwrap();
            assert_eq!(tab_kind(id).as_str(), case["kind"].as_str().unwrap(), "{id}");
            assert_eq!(tab_entity_id(id), case["entity"].as_str().unwrap(), "{id}");
            assert_eq!(hnote_tab(id), case["hnote"].as_str().unwrap(), "{id}");
        }
    }
}
