//! `desktop/e2e/graph-names.spec.ts`: saved graph names persist across a relaunch, and the
//! graph paints a name only on a node with more than one link — one reference leaves both
//! notes unnamed, a second names them, and removing one hides the names again.

use crossterm::event::KeyCode;
use raven_tui::app::AUTOSAVE_MS;
use raven_tui::graph::pane::Row;
use raven_tui::graph::{NO_LINKS, UNTITLED_GRAPH};
use raven_tui::screens::{GRAPH, GRAPH_PANE};

use crate::support::Harness;

/// The pane's row the keyboard is on.
fn go_to(harness: &mut Harness, row: Row) {
    for _ in 0..64 {
        if harness.app.graph.pane.selected == row {
            return;
        }
        harness.key(KeyCode::Down);
    }
    panic!("the pane has no row {row:?}: it stopped on {:?}", harness.app.graph.pane.selected);
}

#[test]
fn created_graph_names_persist_when_the_app_relaunches() {
    let mut harness = Harness::with_notes(120, 40, &[("one", "[[two]]"), ("two", "[[one]]")]);
    harness.alt('3');
    assert_eq!(harness.app.focus, GRAPH);
    // "graph settings", then "new graph".
    harness.key(KeyCode::Char('s'));
    assert_eq!(harness.app.focus, GRAPH_PANE);
    assert!(harness.screen().contains("graph settings"));
    go_to(&mut harness, Row::NewGraph);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.pane.selected, Row::View(0), "the keyboard is in the new view's name");
    assert!(harness.screen().contains(UNTITLED_GRAPH));
    // `fill` replaces the name: erase it, then type.
    for _ in 0..UNTITLED_GRAPH.len() {
        harness.key(KeyCode::Backspace);
    }
    harness.type_text("saved-graph-m3x7k");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.views[0].name, "saved-graph-m3x7k");

    let mut harness = harness.relaunch();
    harness.alt('3');
    harness.key(KeyCode::Char('s'));
    assert_eq!(harness.app.graph.views.len(), 1);
    assert_eq!(harness.app.graph.views[0].name, "saved-graph-m3x7k");
    assert!(harness.screen().contains("saved-graph-m3x7k"), "{}", harness.screen());
    // Escape closes the settings.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, GRAPH);
    assert!(!harness.app.graph.pane.open);
}

/// Replaces the open note's whole text and waits for the save.
fn rewrite(harness: &mut Harness, title: &str, text: &str) {
    harness.open(title);
    harness.ctrl('a');
    harness.paste(text);
    harness.advance(AUTOSAVE_MS);
    assert_eq!(harness.stored(title).as_deref(), Some(text));
}

/// Opens the graph and says which names it painted.
fn open_graph(harness: &mut Harness) -> Vec<String> {
    harness.alt('3');
    harness.graph_labels()
}

#[test]
fn the_graph_paints_names_only_for_linked_nodes_and_hides_them_after_unlinking() {
    let (name, isolated, source) = ("named-node", "isolated", "source");
    let mut harness = Harness::with_notes(120, 40, &[(isolated, isolated), (name, name), (source, source)]);

    // Nothing is linked: no canvas, the invitation instead.
    harness.alt('3');
    assert!(harness.graph_nodes().is_empty());
    assert!(harness.screen().contains(NO_LINKS));
    assert!(harness.screen().contains("0 items · 0 links"));

    // One reference: both ends have a single link, so neither is named.
    rewrite(&mut harness, source, &format!("{source}\n[[{name}]]"));
    let labels = open_graph(&mut harness);
    assert_eq!(harness.graph_nodes().len(), 2, "{:?}", harness.graph_nodes());
    assert!(harness.screen().contains("2 items · 1 links"));
    assert_eq!(labels, Vec::<String>::new(), "one link each: no names");
    let canvas = harness.app.graph.canvas.area;
    let drawn = harness.region(canvas);
    assert!(!drawn.contains(source) && !drawn.contains(name) && !drawn.contains(isolated), "{drawn}");
    assert!(!harness.graph_nodes().contains(&isolated.to_owned()));

    // A second reference back: both now have two links and are named.
    rewrite(&mut harness, name, &format!("{name}\n[[{source}]]"));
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
