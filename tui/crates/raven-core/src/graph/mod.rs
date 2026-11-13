//! The graph's data model — ports of `shared/graph/src/{model,degree,cohesion,core/symbols}.ts`.
//! What is drawn and how it moves is the terminal app's own (plan §6 P7); what the graph
//! *contains* for a set of notes, links and settings is decided here, exactly as on the desktop.

mod cohesion;
mod degree;
mod model;
mod symbols;

#[cfg(test)]
mod tests;

pub use cohesion::{COHESION_PER_REPEL, CohesionNode, apply_cohesion, cohesion_force, cohesion_strength};
pub use degree::{
    EntityLink, EntityRef, compare_by_degree, degree_for, entity_degrees, entity_key, graph_label_font_size,
};
pub use model::{
    Graph, GraphEntity, GraphGroup, GraphLink, GraphNode, GraphSettings, NoteGraphReference, SavedGraph,
    Scope, build_graph, normalize_graph_settings, parse_graph_views,
};
pub use symbols::{DEFAULT_SYMBOL, NODE_SYMBOLS, NodeShape, NodeSymbol, symbol_for};
