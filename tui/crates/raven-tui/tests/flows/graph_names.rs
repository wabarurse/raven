//! `desktop/e2e/graph-names.spec.ts`, minus its saved views (v2 §6 removes them from the
//! terminal app): the graph paints a name only on a node with more than one link — one reference leaves both
//! notes unnamed, a second names them, and removing one hides the names again. The links are
//! made as the spec makes them: `[[` and the name, then the note picked from the list (K2).

use crossterm::event::KeyCode;
use raven_tui::app::AUTOSAVE_MS;
use raven_tui::graph::NO_LINKS;

use crate::support::Harness;

/// Replaces the open note's whole text and waits for the save.
fn rewrite(harness: &mut Harness, title: &str, text: &str) {
    harness.open(title);
    harness.ctrl('a');
    harness.paste(text);
    harness.advance(AUTOSAVE_MS);
    assert_eq!(harness.stored(title).as_deref(), Some(text));
}

/// The spec's `linkTo`: at the end of `from`, type `[[` and the name, pick the note from the
/// list that opens, and wait for the save.
fn link_to(harness: &mut Harness, from: &str, to: &str) {
    harness.open(from);
    harness.chord(KeyCode::End, crossterm::event::KeyModifiers::CONTROL);
    harness.type_text(&format!("\n[[{to}"));
    let offered: Vec<String> = harness
        .app
        .note
        .as_ref()
        .and_then(|open| open.completion.as_ref())
        .map(|popup| popup.labels().into_iter().map(str::to_owned).collect())
        .unwrap_or_default();
    assert_eq!(offered.first().map(String::as_str), Some(to), "{offered:?}");
    harness.key(KeyCode::Enter);
    harness.advance(AUTOSAVE_MS);
    let stored = harness.stored(from).expect("the note is stored");
    assert!(stored.contains(&format!("[[{to}]]")), "{stored}");
}

/// Opens the graph and says which names it painted.
fn open_graph(harness: &mut Harness) -> Vec<String> {
    harness.show_graph();
    harness.graph_labels()
}

#[test]
fn the_graph_paints_names_only_for_linked_nodes_and_hides_them_after_unlinking() {
    let (name, isolated, source) = ("named-node", "isolated", "source");
    let harness = Harness::with_notes(120, 40, &[(isolated, isolated), (name, name), (source, source)]);
    // The spec's graph leaves unlinked notes out: `[graph] orphans = false`.
    harness.set_setting("graph.orphans", "false");
    let mut harness = harness.relaunch();

    // Nothing is linked: no canvas, the invitation instead.
    harness.show_graph();
    assert!(harness.graph_nodes().is_empty());
    assert!(harness.screen().contains(NO_LINKS));
    assert!(harness.screen().contains("0 notes · 0 links"));

    // One reference: both ends have a single link, so neither is named.
    link_to(&mut harness, source, name);
    let labels = open_graph(&mut harness);
    assert_eq!(harness.graph_nodes().len(), 2, "{:?}", harness.graph_nodes());
    assert!(harness.screen().contains("2 notes · 1 link"));
    assert_eq!(labels, Vec::<String>::new(), "one link each: no names");
    let canvas = harness.app.graph.canvas.area;
    let drawn = harness.region(canvas);
    assert!(!drawn.contains(source) && !drawn.contains(name) && !drawn.contains(isolated), "{drawn}");
    assert!(!harness.graph_nodes().contains(&isolated.to_owned()));

    // A second reference back: both now have two links and are named.
    link_to(&mut harness, name, source);
    let labels = open_graph(&mut harness);
    assert!(labels.contains(&name.to_owned()) && labels.contains(&source.to_owned()), "{labels:?}");
    assert!(!labels.contains(&isolated.to_owned()));
    let canvas = harness.app.graph.canvas.area;
    let drawn = harness.region(canvas);
    assert!(drawn.contains(name) && drawn.contains(source) && !drawn.contains(isolated), "{drawn}");

    // Remove the source's reference and rebuild from what was stored: back to one link each.
    rewrite(&mut harness, source, source);
    let mut harness = harness.relaunch();
    let labels = open_graph(&mut harness);
    assert_eq!(harness.graph_nodes().len(), 2);
    assert_eq!(labels, Vec::<String>::new());

    // Filtering the view never deletes the underlying notes.
    assert_eq!(harness.stored(isolated).as_deref(), Some(isolated));
    assert_eq!(harness.app.notes.len(), 3);
}
