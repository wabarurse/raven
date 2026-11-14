//! The graph tab (phase 7): a fixed-seed graph of 60 notes on the braille canvas, with a node
//! lit, with the settings pane open, and a local graph.
//!
//! The layout is the simulation's own — the same 300 steps from the same start every run — so
//! these snapshots also pin it: a change to a force moves the nodes and shows here.

use crossterm::event::KeyCode;
use raven_tui::graph::pane::{Row, Toggle};

use crate::snapshot_at_both_sizes;
use crate::support::Harness;

const WORDS: [&str; 12] = [
    "river", "garden", "library", "mountain", "harbour", "meadow", "orchard", "station", "bridge", "market",
    "forest", "island",
];

fn title(n: usize) -> String {
    format!("{} {}", WORDS[n % WORDS.len()], WORDS[(n / WORDS.len() + 3 * n) % WORDS.len()])
        + &if n >= WORDS.len() { format!(" {}", n / WORDS.len()) } else { String::new() }
}

/// Sixty notes: a few hubs most of the others link to, a chain, two notes that link each
/// other and nothing else, one that links a note that does not exist, and tags on every fifth.
pub(crate) fn sixty() -> Vec<(String, String)> {
    let mut state = 0x9e37_79b9u32;
    let mut next = move |below: usize| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        state as usize % below
    };
    (0..60)
        .map(|n| {
            let mut text = String::new();
            match n {
                0 => {}
                58 => text.push_str(&format!("[[{}]] ", title(59))),
                59 => text.push_str(&format!("[[{}]] ", title(58))),
                _ => {
                    // Half link a hub among the first five, the rest any earlier note.
                    let target = if next(2) == 0 { next(5.min(n)) } else { next(n) };
                    text.push_str(&format!("[[{}]] ", title(target)));
                    if next(4) == 0 {
                        text.push_str(&format!("[[{}]] ", title(next(n))));
                    }
                }
            }
            if n == 30 {
                text.push_str("[[a note not written yet]] ");
            }
            if n % 5 == 0 {
                text.push_str(if n % 10 == 0 { "#project" } else { "#idea" });
            }
            (title(n), text)
        })
        .collect()
}

fn snapshot(name: &str, arrange: impl Fn(&mut Harness)) {
    let notes = sixty();
    let notes: Vec<(&str, &str)> =
        notes.iter().map(|(title, text)| (title.as_str(), text.as_str())).collect();
    snapshot_at_both_sizes(name, &notes, |harness| {
        harness.alt('3');
        arrange(harness);
    });
}

#[test]
fn sixty_notes() {
    snapshot("graph_sixty", |harness| {
        assert_eq!(harness.graph_nodes().len(), 61, "sixty notes and the one not written yet");
        assert!(!harness.app.graph.settling);
    });
}

#[test]
fn a_focused_node_lights_its_neighbours_and_dims_the_rest() {
    snapshot("graph_focus", |harness| {
        harness.key(KeyCode::Tab);
        harness.key(KeyCode::Tab);
    });
}

#[test]
fn the_settings_pane_with_tags_arrows_and_a_group() {
    snapshot("graph_pane", |harness| {
        harness.key(KeyCode::Char('s'));
        harness.pane_go(Row::Toggle(Toggle::Tags));
        harness.key(KeyCode::Enter);
        harness.pane_go(Row::Toggle(Toggle::Arrows));
        harness.key(KeyCode::Enter);
        harness.pane_go(Row::AddGroup);
        harness.key(KeyCode::Enter);
        harness.type_text("tag:project");
    });
}

#[test]
fn a_local_graph() {
    let notes = sixty();
    let notes: Vec<(&str, &str)> =
        notes.iter().map(|(title, text)| (title.as_str(), text.as_str())).collect();
    snapshot_at_both_sizes("graph_local", &notes, |harness| {
        harness.open(&title(2));
        harness.alt('m');
        harness.choose("local graph");
        harness.key(KeyCode::Char('s'));
    });
}
