//! Port of `shared/graph/src/model.ts`: graph settings, saved views and the pure construction of
//! the graph from entities, authored relationships and note references.

use std::collections::{HashMap, HashSet};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::degree::EntityLink;
use crate::text::js_trim;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Scope {
    #[default]
    All,
    Notes,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct GraphGroup {
    pub query: String,
    pub color: String,
}

/// The stored settings blob, field for field (`JSON.stringify` of the desktop's `GraphSettings`).
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GraphSettings {
    pub scope: Scope,
    pub query: String,
    pub orphans: bool,
    pub existing_only: bool,
    pub focus: String,
    pub depth: u8,
    pub incoming: bool,
    pub outgoing: bool,
    pub neighbors: bool,
    pub tags: bool,
    pub attachments: bool,
    pub arrows: bool,
    pub labels: f64,
    pub node_size: f64,
    pub link_width: f64,
    pub repel: f64,
    pub groups: Vec<GraphGroup>,
    /// Bumped when a default flips, so a blob written under the old default is not mistaken for
    /// a choice. Always 2.
    pub version: u8,
}

/// Attachments are off by default so the app's graph matches the shared web graph
/// (`backend/internal/share/graph.go`), which never draws them.
impl Default for GraphSettings {
    fn default() -> Self {
        Self {
            scope: Scope::All,
            query: String::new(),
            orphans: false,
            existing_only: false,
            focus: String::new(),
            depth: 1,
            incoming: true,
            outgoing: true,
            neighbors: false,
            tags: false,
            attachments: false,
            arrows: false,
            labels: 1.0,
            node_size: 1.0,
            link_width: 1.5,
            repel: 240.0,
            groups: Vec::new(),
            version: 2,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct SavedGraph {
    pub id: String,
    pub name: String,
    pub settings: GraphSettings,
}

/// `#` and six hex digits, either case.
fn is_hex_color(text: &str) -> bool {
    text.len() == 7 && text.starts_with('#') && text[1..].bytes().all(|b| b.is_ascii_hexdigit())
}

/// Stored settings → valid settings: unknown or mistyped fields fall back to the defaults and
/// numbers are clamped to the sliders' ranges.
pub fn normalize_graph_settings(value: &Value) -> GraphSettings {
    let mut result = GraphSettings::default();
    let Some(source) = value.as_object() else {
        return result;
    };
    if source.get("scope").and_then(Value::as_str) == Some("notes") {
        result.scope = Scope::Notes;
    }
    let text = |key: &str, into: &mut String| {
        if let Some(value) = source.get(key).and_then(Value::as_str) {
            *into = value.to_string();
        }
    };
    text("query", &mut result.query);
    text("focus", &mut result.focus);
    let flag = |key: &str, into: &mut bool| {
        if let Some(value) = source.get(key).and_then(Value::as_bool) {
            *into = value;
        }
    };
    flag("orphans", &mut result.orphans);
    flag("existingOnly", &mut result.existing_only);
    flag("incoming", &mut result.incoming);
    flag("outgoing", &mut result.outgoing);
    flag("neighbors", &mut result.neighbors);
    flag("tags", &mut result.tags);
    flag("arrows", &mut result.arrows);
    // Before version 2 attachments defaulted to on and every stored blob carried that default;
    // only a version-2 blob records a choice.
    if source.get("version").and_then(Value::as_f64) == Some(2.0) {
        flag("attachments", &mut result.attachments);
    }
    let number = |key: &str, low: f64, high: f64, into: &mut f64| {
        if let Some(value) = source.get(key).and_then(Value::as_f64).filter(|value| value.is_finite()) {
            *into = value.clamp(low, high);
        }
    };
    let mut depth = f64::from(result.depth);
    number("depth", 1.0, 5.0, &mut depth);
    number("labels", 0.0, 2.0, &mut result.labels);
    number("nodeSize", 0.5, 3.0, &mut result.node_size);
    number("linkWidth", 0.5, 5.0, &mut result.link_width);
    number("repel", 20.0, 800.0, &mut result.repel);
    // `Math.round`: halves go up.
    result.depth = (depth + 0.5).floor() as u8;
    if let Some(groups) = source.get("groups").and_then(Value::as_array) {
        result.groups = groups
            .iter()
            .filter_map(|group| {
                let query = group.get("query")?.as_str()?;
                let color = group.get("color")?.as_str().filter(|color| is_hex_color(color))?;
                Some(GraphGroup { query: query.to_string(), color: color.to_string() })
            })
            .collect();
    }
    result
}

/// The stored list of saved views. Anything unreadable is no views at all.
pub fn parse_graph_views(value: Option<&str>) -> Vec<SavedGraph> {
    let Ok(Value::Array(views)) = serde_json::from_str::<Value>(value.unwrap_or("[]")) else {
        return Vec::new();
    };
    views
        .iter()
        .filter_map(|view| {
            Some(SavedGraph {
                id: view.get("id")?.as_str()?.to_string(),
                name: view.get("name")?.as_str()?.to_string(),
                settings: normalize_graph_settings(view.get("settings").unwrap_or(&Value::Null)),
            })
        })
        .collect()
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct GraphEntity {
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
    pub label: String,
    #[serde(default)]
    pub tags: Option<Vec<String>>,
}

/// A reference found in a note: resolved (`target_id`), unresolved, or pointing at another
/// kind of entity (`hnote:…`, `file:…`, `email:…` in `target`).
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteGraphReference {
    pub source_id: String,
    #[serde(default)]
    pub target_id: Option<String>,
    pub target: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GraphNode {
    /// `<type>:<id>`.
    pub id: String,
    pub label: String,
    pub kind: String,
    /// Node size: one more than the degree.
    pub val: usize,
    pub degree: usize,
    /// A link points here but no entity exists.
    pub missing: bool,
    pub tags: Option<Vec<String>>,
    /// The colour of the first matching group, if any.
    pub color: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct GraphLink {
    pub source: String,
    pub target: String,
    pub directed: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Graph {
    pub nodes: Vec<GraphNode>,
    pub links: Vec<GraphLink>,
}

/// Nodes in first-insertion order, addressable by id — a JavaScript `Map`.
#[derive(Default)]
struct Nodes {
    list: Vec<GraphNode>,
    at: HashMap<String, usize>,
}

impl Nodes {
    /// `map.set`: a repeated id replaces the node and keeps its place.
    fn set(&mut self, node: GraphNode) {
        match self.at.get(&node.id) {
            Some(&at) => self.list[at] = node,
            None => {
                self.at.insert(node.id.clone(), self.list.len());
                self.list.push(node);
            }
        }
    }
}

#[derive(Default)]
struct Links {
    list: Vec<GraphLink>,
    seen: HashSet<GraphLink>,
}

fn add(nodes: &mut Nodes, links: &mut Links, source: String, target: String, directed: bool) {
    if source == target && directed {
        return;
    }
    let link = GraphLink { source, target, directed };
    if !links.seen.insert(link.clone()) {
        return;
    }
    for id in [&link.source, &link.target] {
        if !nodes.at.contains_key(id) {
            let (kind, label) = id.split_once(':').unwrap_or((id, id));
            nodes.set(GraphNode {
                id: id.clone(),
                label: label.to_string(),
                kind: kind.to_string(),
                val: 1,
                degree: 0,
                missing: true,
                tags: None,
                color: None,
            });
        }
    }
    links.list.push(link);
}

/// Everything before the first `#`.
fn before_hash(target: &str) -> &str {
    target.split('#').next().unwrap_or(target)
}

fn tag_of(query: &str) -> &str {
    let tag = &query[4..];
    tag.strip_prefix('#').unwrap_or(tag)
}

/// Pure, non-mutating graph construction. Authored relationships and references are distinct
/// inputs.
pub fn build_graph(
    entities: &[GraphEntity],
    relationships: &[EntityLink],
    references: &[NoteGraphReference],
    settings: &GraphSettings,
) -> Graph {
    let mut nodes = Nodes::default();
    let mut links = Links::default();
    for entity in entities {
        nodes.set(GraphNode {
            id: format!("{}:{}", entity.kind, entity.id),
            label: entity.label.clone(),
            kind: entity.kind.clone(),
            val: 1,
            degree: 0,
            missing: false,
            tags: entity.tags.clone(),
            color: None,
        });
    }
    let all = settings.scope == Scope::All;
    if all {
        for edge in relationships {
            let a = format!("{}:{}", edge.entity_a_type, edge.entity_a_id);
            let b = format!("{}:{}", edge.entity_b_type, edge.entity_b_id);
            add(&mut nodes, &mut links, a, b, false);
        }
    }
    for reference in references {
        let source = format!("note:{}", reference.source_id);
        let target = &reference.target;
        let file = target.starts_with("file:");
        if file || target.starts_with("hnote:") || target.starts_with("email:") {
            if all || (file && settings.attachments) {
                add(&mut nodes, &mut links, source, before_hash(target).to_string(), true);
            }
        } else {
            let to = match reference.target_id.as_deref().filter(|id| !id.is_empty()) {
                Some(id) => format!("note:{id}"),
                None => format!("missing:{}", before_hash(target)),
            };
            add(&mut nodes, &mut links, source, to, true);
        }
    }
    if settings.tags {
        for entity in entities.iter().filter(|entity| entity.kind == "note") {
            for tag in entity.tags.iter().flatten() {
                let id = format!("tag:{tag}");
                nodes.set(GraphNode {
                    id: id.clone(),
                    label: format!("#{tag}"),
                    kind: "tag".into(),
                    val: 1,
                    degree: 0,
                    missing: false,
                    tags: None,
                    color: None,
                });
                add(&mut nodes, &mut links, format!("note:{}", entity.id), id, true);
            }
        }
    }
    let (nodes, links) = (nodes, links.list);

    let query = js_trim(&settings.query).to_lowercase();
    let mut allowed: Vec<bool> = nodes
        .list
        .iter()
        .map(|node| {
            if settings.existing_only && node.missing {
                return false;
            }
            if node.kind == "file" && !settings.attachments {
                return false;
            }
            if !all && !matches!(node.kind.as_str(), "note" | "missing" | "tag" | "file") {
                return false;
            }
            if query.is_empty() {
                true
            } else if query.starts_with("tag:") {
                node.tags.iter().flatten().any(|tag| tag.to_lowercase() == tag_of(&query))
            } else {
                node.label.to_lowercase().contains(&query)
            }
        })
        .collect();

    let ends: Vec<(usize, usize)> =
        links.iter().map(|link| (nodes.at[&link.source], nodes.at[&link.target])).collect();
    let mut connected = vec![false; nodes.list.len()];
    for &(source, target) in &ends {
        connected[source] = true;
        connected[target] = true;
    }
    let focused = !settings.focus.is_empty();
    let focus = nodes.at.get(&settings.focus).copied();
    let mut traversed = vec![false; links.len()];
    if focused {
        let mut included = vec![false; nodes.list.len()];
        // A focus that is not in the graph reaches nothing, and nothing is left.
        if let Some(focus) = focus {
            let mut touching: Vec<Vec<usize>> = vec![Vec::new(); nodes.list.len()];
            for (at, &(source, target)) in ends.iter().enumerate() {
                touching[source].push(at);
                if target != source {
                    touching[target].push(at);
                }
            }
            included[focus] = true;
            let mut frontier = vec![focus];
            for _ in 0..settings.depth {
                let mut next = Vec::new();
                for &id in &frontier {
                    for &at in &touching[id] {
                        let (source, target) = ends[at];
                        let directed = links[at].directed;
                        if source == id && (settings.outgoing || !directed) {
                            next.push(target);
                            traversed[at] = true;
                        }
                        if target == id && (settings.incoming || !directed) {
                            next.push(source);
                            traversed[at] = true;
                        }
                    }
                }
                frontier.clear();
                for id in next {
                    if !included[id] {
                        included[id] = true;
                        frontier.push(id);
                    }
                }
            }
        }
        for (allowed, included) in allowed.iter_mut().zip(&included) {
            *allowed &= *included;
        }
    }

    let mut degree = vec![0usize; nodes.list.len()];
    let mut visible_links = Vec::new();
    for (at, link) in links.into_iter().enumerate() {
        let (source, target) = ends[at];
        let visible = allowed[source]
            && allowed[target]
            && if !focused {
                true
            } else if Some(source) == focus {
                settings.outgoing || !link.directed
            } else if Some(target) == focus {
                settings.incoming || !link.directed
            } else {
                settings.neighbors || traversed[at]
            };
        if visible {
            degree[source] += 1;
            degree[target] += 1;
            visible_links.push(link);
        }
    }

    let groups: Vec<(&GraphGroup, String)> = settings
        .groups
        .iter()
        .filter(|group| !group.query.is_empty())
        .map(|group| (group, group.query.to_lowercase()))
        .collect();
    let visible_nodes = nodes
        .list
        .into_iter()
        .enumerate()
        .filter(|(at, _)| allowed[*at] && (settings.orphans || connected[*at] || Some(*at) == focus))
        .map(|(at, node)| {
            let color = groups
                .iter()
                .find(|(group, lowered)| {
                    if group.query.starts_with("tag:") {
                        node.tags.iter().flatten().any(|tag| tag == tag_of(&group.query))
                    } else {
                        node.label.to_lowercase().contains(lowered.as_str())
                    }
                })
                .map(|(group, _)| group.color.clone());
            GraphNode { val: 1 + degree[at], degree: degree[at], color, ..node }
        })
        .collect();
    Graph { nodes: visible_nodes, links: visible_links }
}
