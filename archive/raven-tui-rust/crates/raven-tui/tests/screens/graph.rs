//! The graph page (v2 V7, view only): a fixed-seed graph of 60 notes on the braille canvas,
//! with a node focused, and with the `/` filter dimming what does not match — at 120×40 and
//! 80×24, the two sizes of v2 §1.1.
//!
//! The layout is the simulation's own — the same 300 steps from the same start every run — so
//! these snapshots also pin it: a change to a force moves the nodes and shows here.

use crossterm::event::KeyCode;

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
        harness.show_graph();
        arrange(harness);
    });
}

#[test]
fn sixty_notes() {
    snapshot("graph_sixty", |harness| {
        // Sixty notes, the one not written yet and the two tags (`[graph] tags = true`).
        assert_eq!(harness.graph_nodes().len(), 63);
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
fn the_filter_dims_what_does_not_match() {
    snapshot("graph_filter", |harness| {
        harness.key(KeyCode::Char('/'));
        harness.type_text("tag:project");
        harness.key(KeyCode::Enter);
    });
}
