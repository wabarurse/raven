//! Port of `shared/graph/src/degree.ts`: how many links touch each entity.

use std::cmp::Ordering;
use std::collections::HashMap;

use serde::Deserialize;

/// An authored relationship between two entities (the `links` table), undirected.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EntityLink {
    pub entity_a_type: String,
    pub entity_a_id: String,
    pub entity_b_type: String,
    pub entity_b_id: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct EntityRef {
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
}

pub fn entity_key(kind: &str, id: &str) -> String {
    format!("{kind}:{id}")
}

/// Count the links incident to each entity in an undirected graph.
pub fn entity_degrees(links: &[EntityLink]) -> HashMap<String, usize> {
    let mut degrees = HashMap::new();
    for link in links {
        *degrees.entry(entity_key(&link.entity_a_type, &link.entity_a_id)).or_insert(0) += 1;
        *degrees.entry(entity_key(&link.entity_b_type, &link.entity_b_id)).or_insert(0) += 1;
    }
    degrees
}

pub fn degree_for(degrees: &HashMap<String, usize>, kind: &str, id: &str) -> usize {
    degrees.get(&entity_key(kind, id)).copied().unwrap_or(0)
}

/// Highest degree first — the comparator link suggestions are sorted with.
pub fn compare_by_degree(degrees: &HashMap<String, usize>, a: &EntityRef, b: &EntityRef) -> Ordering {
    degree_for(degrees, &b.kind, &b.id).cmp(&degree_for(degrees, &a.kind, &a.id))
}

/// A gentle square-root scale keeps large graphs readable while preserving hierarchy.
pub fn graph_label_font_size(degree: f64) -> f64 {
    10.0 + degree.max(0.0).sqrt() * 3.0
}
