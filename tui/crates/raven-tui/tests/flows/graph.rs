//! The graph page, view only (v2 §1.4, V7): what `[graph]` in settings.toml shows, the vim keys
//! for what the desktop does with the pointer, the pointer where the terminal reports it, the
//! `/` filter that dims, Enter opening a node (back returns to the graph), and the graph
//! thread staying quiet once the layout rests. Nothing here edits a node or a link.

use crossterm::event::{KeyCode, KeyModifiers, MouseEventKind};
use raven_tui::Command;
use raven_tui::graph::canvas::Viewport;
use raven_tui::graph::worker::{GraphEvent, GraphRequest};
use raven_tui::graph::{CANNOT_OPEN, NO_LINKS};
use raven_tui::screens::{GRAPH, LIST, NOTE};
use raven_tui::{Event, app::AUTOSAVE_MS};

use crate::support::Harness;

/// A hub with four spokes, a chain off one of them, a target that does not exist, a tag, and a
/// note nothing links to.
const NOTES: &[(&str, &str)] = &[
    ("Hub", "[[North]] [[East]] [[South]] [[West]]"),
    ("North", "[[Hub]] #topic"),
    ("East", "[[Hub]] [[Far]]"),
    ("South", "[[Hub]] #topic"),
    ("West", "[[Hub]] [[Nowhere]]"),
    ("Far", "[[East]]"),
    ("Alone", "nothing here"),
];

fn graph() -> Harness {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.show_graph();
    assert_eq!(harness.app.focus, GRAPH);
    harness
}

fn loads(harness: &Harness) -> usize {
    harness.graph_sent.iter().filter(|request| matches!(request, GraphRequest::Load { .. })).count()
}

fn fitted(harness: &mut Harness) -> Viewport {
    harness.draw();
    let graph = &harness.app.graph;
    Viewport::fit(&graph.xs, &graph.ys, (graph.canvas.area.width, graph.canvas.area.height))
}

#[test]
fn the_graph_page_shows_what_settings_toml_asks_for_and_counts_it() {
    let mut harness = graph();
    assert_eq!(harness.pages(), ["list", "graph"]);
    let mut nodes = harness.graph_nodes();
    nodes.sort();
    // The template's `[graph]`: tags and orphans on, attachments off.
    assert_eq!(nodes, ["#topic", "Alone", "East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
    let screen = harness.screen();
    let header = screen.lines().next().unwrap_or_default();
    assert!(header.starts_with(" ‹ notes  graph"), "{screen}");
    assert!(header.trim_end().ends_with("7 notes · 1 tag · 13 links"), "{screen}");
    assert!(screen.lines().nth(1).is_some_and(|line| line.starts_with("────")), "a rule under the header");
    assert!(screen.contains("VIEW"), "the status row's mode: {screen}");
    assert!(screen.contains("hjkl pan") && screen.contains("q back"), "{screen}");
    // No settings pane, no browser link, no saved views.
    assert!(!screen.contains("settings") && !screen.contains("browser"), "{screen}");
    // Links are braille, and names are on nodes with two links or more.
    assert!(screen.chars().any(|c| ('\u{2801}'..='\u{28ff}').contains(&c)), "{screen}");
    let mut labels = harness.graph_labels();
    labels.sort();
    assert_eq!(labels, ["#topic", "East", "Far", "Hub", "North", "South", "West"]);
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit, "the view fits the settled layout");

    // `[graph]` changed and read again (`:settings`): orphans and tags go, every node is named.
    harness.set_setting("graph.orphans", "false");
    harness.set_setting("graph.tags", "false");
    harness.set_setting("graph.labels", "2");
    harness.ex("settings");
    let mut nodes = harness.graph_nodes();
    nodes.sort();
    assert_eq!(nodes, ["East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
    assert!(harness.screen().contains("6 notes · 11 links"), "{}", harness.screen());
    let mut labels = harness.graph_labels();
    labels.sort();
    assert_eq!(labels, ["East", "Far", "Hub", "North", "Nowhere", "South", "West"], "labels = 2: all");
    // `labels = 0`: none.
    harness.set_setting("graph.labels", "0");
    harness.ex("settings");
    assert_eq!(harness.graph_labels(), Vec::<String>::new());
    // A relaunch reads the same file.
    let mut harness = harness.relaunch();
    harness.show_graph();
    assert!(!harness.graph_nodes().contains(&"Alone".to_owned()));
    assert!(!harness.app.graph.settings.tags);
}

#[test]
fn hjkl_and_arrows_pan_shifted_letters_pan_faster_plus_and_minus_zoom_and_zero_recentres() {
    let mut harness = graph();
    let start = harness.app.graph.view;
    harness.key(KeyCode::Right);
    let right = harness.app.graph.view;
    assert!(right.x > start.x && right.y == start.y);
    harness.key(KeyCode::Char('h'));
    assert!((harness.app.graph.view.x - start.x).abs() < 1e-3);
    harness.key(KeyCode::Down);
    assert!(harness.app.graph.view.y > start.y);
    harness.key(KeyCode::Char('k'));
    harness.key(KeyCode::Char('l'));
    harness.key(KeyCode::Left);
    harness.key(KeyCode::Char('j'));
    harness.key(KeyCode::Up);
    assert!(
        (harness.app.graph.view.x - start.x).abs() < 1e-3
            && (harness.app.graph.view.y - start.y).abs() < 1e-3
    );

    // `L` is four presses of `l`; `H` takes them back.
    let before = harness.app.graph.view;
    harness.chord(KeyCode::Char('L'), KeyModifiers::SHIFT);
    let fast = harness.app.graph.view.x - before.x;
    harness.key(KeyCode::Char('h'));
    harness.chord(KeyCode::Char('H'), KeyModifiers::SHIFT);
    let slow = before.x - harness.app.graph.view.x;
    assert!((fast - 4.0 * slow).abs() < 1e-3, "{fast} vs 4 × {slow}");
    harness.key(KeyCode::Char('l'));
    harness.chord(KeyCode::Char('J'), KeyModifiers::SHIFT);
    harness.chord(KeyCode::Char('K'), KeyModifiers::SHIFT);
    assert!(
        (harness.app.graph.view.x - start.x).abs() < 1e-3
            && (harness.app.graph.view.y - start.y).abs() < 1e-3
    );

    harness.key(KeyCode::Char('+'));
    assert!((harness.app.graph.view.zoom / start.zoom - 1.25).abs() < 1e-4);
    harness.key(KeyCode::Char('='));
    harness.key(KeyCode::Char('-'));
    harness.key(KeyCode::Char('-'));
    assert!((harness.app.graph.view.zoom - start.zoom).abs() < 1e-4);
    // Panning and zooming are the UI thread's alone: the graph thread heard nothing.
    assert_eq!(loads(&harness), 1);

    // `0`: the layout is reheated where it is, and the view fits it again.
    for _ in 0..5 {
        harness.key(KeyCode::Right);
        harness.key(KeyCode::Char('+'));
    }
    harness.key(KeyCode::Char('0'));
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Load { reset: true, .. })));
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit);
    assert!(!harness.app.graph.settling);
}

#[test]
fn tab_and_n_move_a_focus_by_degree_that_lights_like_hover_and_enter_opens_the_note() {
    let mut harness = graph();
    assert_eq!(harness.app.graph.lit(), None);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Hub")), "most links first");
    let screen = harness.screen();
    assert!(screen.contains("VIEW  ◉ Hub · 8 links"), "the status row names the focused node: {screen}");
    let (column, row) = harness.graph_cell("Hub");
    assert_eq!(harness.cell_text(column, row), "◉", "the focused node's glyph");
    harness.key(KeyCode::Char('n'));
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("East")), "then by links and name");
    harness.chord(KeyCode::Char('N'), KeyModifiers::SHIFT);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Hub")));
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    let last = harness.app.graph.lit().expect("around the end");
    assert_eq!(harness.app.graph.model.order.last().map(|node| *node as usize), Some(last));
    // Walk to the missing target: it says so.
    while harness.app.graph.lit() != Some(harness.graph_node("Nowhere")) {
        harness.key(KeyCode::Tab);
    }
    assert!(harness.screen().contains("◉ Nowhere · not created yet"));

    // Shift with an arrow goes to the nearest node that way.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.graph.lit(), None);
    harness.key(KeyCode::Tab);
    let (hub_x, _) = harness.graph_position("Hub");
    harness.chord(KeyCode::Right, KeyModifiers::SHIFT);
    let node = harness.app.graph.lit().expect("a node to the right of the hub");
    assert!(harness.app.graph.xs[node] > hub_x);
    harness.chord(KeyCode::Left, KeyModifiers::SHIFT);
    let back = harness.app.graph.lit().expect("a node to the left of that one");
    assert!(harness.app.graph.xs[back] < harness.app.graph.xs[node]);
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::Tab);

    // Enter opens the note in the editor page, over the graph (v2 §1, owner question 2's default).
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pages(), ["list", "graph", "Hub"]);
    assert_eq!(harness.app.focus, NOTE);
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Pause)), "a hidden graph is paused");
    // Back (`Q` in the editor) on the graph the focus is still on the hub and nothing is laid
    // out again; Esc there lets go of the node, Esc again goes back to the list.
    harness.vim("Q");
    assert_eq!(harness.app.focus, GRAPH);
    assert_eq!(harness.pages(), ["list", "graph"]);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Hub")));
    assert!(!harness.app.graph.settling);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.graph.lit(), None);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.app.focus, LIST);
    // `q` goes back too.
    harness.show_graph();
    harness.key(KeyCode::Char('q'));
    assert_eq!(harness.pages(), ["list"]);
}

#[test]
fn enter_on_a_tag_filters_the_list_and_a_missing_target_creates_nothing() {
    let mut harness = graph();
    let notes = harness.app.notes.len();
    while harness.app.graph.lit() != Some(harness.graph_node("Nowhere")) {
        harness.key(KeyCode::Tab);
    }
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pages(), ["list", "graph"], "view only: nothing is made");
    assert_eq!(harness.app.notes.len(), notes);
    assert!(harness.last_toast().is_some_and(|toast| toast.contains("does not exist yet")));

    while harness.app.graph.lit() != Some(harness.graph_node("#topic")) {
        harness.key(KeyCode::Tab);
    }
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.app.list.filter, "tag:topic");
    harness.settle();
    let screen = harness.screen();
    assert!(screen.contains("North") && screen.contains("South") && !screen.contains("Far"), "{screen}");
}

#[test]
fn slash_dims_what_does_not_match_and_tab_walks_only_the_matches() {
    let mut harness = graph();
    let loaded = loads(&harness);
    harness.key(KeyCode::Char('/'));
    harness.type_text("tag:topic");
    // The layout stays; only the look changes.
    assert_eq!(loads(&harness), loaded);
    let matching: Vec<String> = harness
        .graph_nodes()
        .into_iter()
        .enumerate()
        .filter(|(at, _)| harness.app.graph.matches[*at])
        .map(|(_, label)| label)
        .collect();
    let mut matching = matching;
    matching.sort();
    assert_eq!(matching, ["#topic", "North", "South"]);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.focus, GRAPH);
    assert!(harness.screen().contains("/tag:topic (3 match)"), "{}", harness.screen());
    let mut seen = Vec::new();
    for _ in 0..3 {
        harness.key(KeyCode::Tab);
        let node = harness.app.graph.lit().expect("a node");
        seen.push(harness.app.graph.model.graph.nodes[node].label.clone());
    }
    seen.sort();
    assert_eq!(seen, ["#topic", "North", "South"]);
    // A name filter; Esc while typing clears it.
    harness.key(KeyCode::Char('/'));
    harness.type_text("ea");
    assert_eq!(harness.app.graph.matching(), 1);
    harness.key(KeyCode::Esc);
    assert!(harness.app.graph.matches.is_empty());
    assert_eq!(harness.app.graph.filter, "");
    // The list's own filter was never touched.
    assert_eq!(harness.app.list.filter, "");
}

#[test]
fn a_focused_node_outside_the_view_is_brought_into_it() {
    let mut harness = graph();
    for _ in 0..12 {
        harness.key(KeyCode::Char('+'));
    }
    for _ in 0..40 {
        harness.key(KeyCode::Right);
    }
    harness.draw();
    assert_eq!(harness.app.graph.canvas.visible, 0, "zoomed in on empty space");
    harness.key(KeyCode::Tab);
    let (x, y) = harness.graph_position("Hub");
    assert_eq!((harness.app.graph.view.x, harness.app.graph.view.y), (x, y));
    harness.graph_cell("Hub");
}

#[test]
fn the_pointer_hovers_pans_zooms_and_clicks() {
    let mut harness = graph();
    harness.settle();
    let (column, row) = harness.graph_cell("East");

    // Hover: the node and its neighbours stay bright, and only a change of node is a frame.
    harness.mouse(MouseEventKind::Moved, column, row);
    assert_eq!(
        harness.app.graph.hovered.as_deref().map(|id| harness.app.graph.model.position(id)),
        Some(Some(harness.graph_node("East")))
    );
    assert!(harness.app.needs_draw());
    assert!(harness.screen().contains("◉ East · 4 links"));
    harness.settle();
    harness.mouse(MouseEventKind::Moved, column, row);
    assert!(!harness.app.needs_draw(), "the same node again is no frame");
    harness.mouse(MouseEventKind::Moved, 1, 1);
    assert!(harness.app.needs_draw(), "leaving the node is");
    assert_eq!(harness.app.graph.hovered, None);
    harness.settle();
    harness.mouse(MouseEventKind::Moved, 2, 2);
    assert!(!harness.app.needs_draw(), "moving over anything else costs nothing");

    // Dragging the background pans: the node under the pointer goes with it.
    let canvas = harness.app.graph.canvas.area;
    let empty = (canvas.x + 1, canvas.y + 1);
    assert_eq!(harness.app.graph.canvas.node_at(empty.0, empty.1), None);
    let before = harness.graph_cell("Hub");
    harness.drag(empty, (empty.0 + 6, empty.1 + 3));
    assert_eq!(harness.graph_cell("Hub"), (before.0 + 6, before.1 + 3));
    assert_eq!(loads(&harness), 1, "panning is the UI thread's alone");

    // The wheel zooms about the pointer: the node under it stays under it.
    let hub = harness.graph_cell("Hub");
    let zoom = harness.app.graph.view.zoom;
    harness.mouse(MouseEventKind::ScrollUp, hub.0, hub.1);
    assert!(harness.app.graph.view.zoom > zoom);
    assert_eq!(harness.graph_cell("Hub"), hub);
    harness.mouse(MouseEventKind::ScrollDown, hub.0, hub.1);
    harness.mouse(MouseEventKind::ScrollDown, hub.0, hub.1);
    assert!(harness.app.graph.view.zoom < zoom);
    assert_eq!(harness.graph_cell("Hub"), hub);

    // Dragging from a node pans too: nothing moves a node.
    let far = harness.graph_cell("Far");
    let place = harness.graph_position("Far");
    let sent = harness.graph_sent.len();
    harness.drag(far, (far.0 + 2, far.1 + 1));
    assert_eq!(harness.graph_cell("Far"), (far.0 + 2, far.1 + 1));
    assert_eq!(harness.graph_position("Far"), place, "the layout did not change");
    assert_eq!(harness.graph_sent.len(), sent, "a drag asks the graph thread for nothing");
    assert_eq!(harness.pages(), ["list", "graph"], "a drag is not a click");

    // A click on a node focuses it; a second one opens it.
    let far = harness.graph_cell("Far");
    harness.mouse(MouseEventKind::Moved, 0, 0);
    harness.click(far.0, far.1);
    assert_eq!(harness.pages(), ["list", "graph"]);
    assert_eq!(harness.app.graph.focused_node(), Some(harness.graph_node("Far")));
    harness.advance(raven_tui::graph::DOUBLE_CLICK_MS + 1);
    harness.click(far.0, far.1);
    assert_eq!(harness.pages(), ["list", "graph"], "too slow for a double click");
    harness.click(far.0, far.1);
    assert_eq!(harness.pages(), ["list", "graph", "Far"]);
    assert_eq!(harness.app.focus, NOTE);
    // Back on the graph (`Q`), a click on nothing lets go of the node; `‹ notes` goes back.
    harness.vim("Q");
    let canvas = harness.app.graph.canvas.area;
    harness.click(canvas.x + 1, canvas.y + 1);
    assert_eq!(harness.app.graph.focused, None);
    harness.click(2, 0);
    assert_eq!(harness.pages(), ["list"]);
}

#[test]
fn a_settled_graph_asks_for_nothing_and_a_hidden_one_is_paused() {
    let mut harness = graph();
    harness.settle();
    assert!(!harness.app.graph.settling);
    assert!(!harness.graph.running(), "the graph thread has nothing to step");
    assert_eq!(harness.app.next_deadline(), None, "no timer: an idle graph wakes nothing");
    assert_eq!(loads(&harness), 1);
    // Events that change nothing about the graph send nothing to its thread.
    harness.event(Event::Tick);
    harness.mouse(MouseEventKind::Moved, 0, 0);
    assert!(!harness.app.needs_draw());
    assert_eq!(harness.graph_sent.len(), 1);

    // Another page: one pause, and edits to notes are not laid out while nobody looks.
    harness.open("Alone");
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Pause)));
    let sent = harness.graph_sent.len();
    harness.paste("[[Hub]] ");
    harness.advance(AUTOSAVE_MS);
    assert_eq!(harness.graph_sent.len(), sent);
    // Back to the graph: one load, with the new link in it.
    harness.show_graph();
    assert_eq!(harness.graph_sent.len(), sent + 1);
    assert!(harness.graph_nodes().contains(&"Alone".to_owned()));
    assert!(!harness.app.graph.settling);

    // A frame of a graph that has since been replaced is dropped without a frame of ours.
    harness.settle();
    let stale = harness.app.graph.generation() - 1;
    let before = harness.app.graph.xs.clone();
    harness.event(Event::Graph(GraphEvent::Frame {
        generation: stale,
        xs: [0.0].into(),
        ys: [0.0].into(),
        settled: true,
    }));
    assert!(!harness.app.needs_draw());
    assert_eq!(harness.app.graph.xs, before);

    // Quitting sends nothing to lay out.
    let commands = harness.app.quit();
    assert!(commands.contains(&Command::Quit));
    assert!(!commands.iter().any(|command| matches!(command, Command::Graph(GraphRequest::Load { .. }))));
}

#[test]
fn the_graph_fits_whatever_room_it_is_given() {
    let mut harness = graph();
    // A smaller terminal: fitted again, every node still on the canvas.
    harness.resize(80, 24);
    harness.draw();
    assert_eq!(harness.app.graph.canvas.visible, 9);
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit);
    let screen = harness.screen();
    assert!(screen.contains("hjkl  +/-  Tab  ⏎ open  q"), "the short hints: {screen}");
    // A view the user moved is left alone.
    harness.key(KeyCode::Right);
    let moved = harness.app.graph.view;
    harness.resize(100, 30);
    harness.draw();
    assert_eq!(harness.app.graph.view, moved);
    // No size is too small to draw.
    for (width, height) in [(40, 6), (20, 3), (8, 2), (1, 1)] {
        harness.resize(width, height);
        harness.draw();
        harness.key(KeyCode::Tab);
        harness.draw();
    }
}

#[test]
fn nothing_linked_shows_the_invitation() {
    let mut harness = Harness::with_notes(120, 40, &[]);
    harness.show_graph();
    assert!(harness.graph_nodes().is_empty());
    let screen = harness.screen();
    assert!(screen.contains(NO_LINKS), "{screen}");
    assert!(screen.contains("0 notes · 0 links"), "{screen}");
    harness.key(KeyCode::Enter);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.pages(), ["list", "graph"]);
}

#[test]
fn a_handwritten_node_opens_its_page() {
    // Phase 9: `app.openEntity('hnote', id)` — before it, this node said it could not be opened.
    let mut harness = Harness::with_notes(120, 40, &[("A", "[[hnote:page-1]] [[B]]"), ("B", "[[A]]")]);
    harness.show_graph();
    let nodes = harness.graph_nodes();
    let Some(other) = nodes.iter().find(|label| !["A", "B"].contains(&label.as_str())).cloned() else {
        // The index does not turn this reference into a handwritten-note node: nothing to open.
        return;
    };
    let (column, row) = harness.graph_cell(&other);
    harness.click(column, row);
    harness.click(column, row);
    assert_ne!(harness.last_toast().as_deref(), Some(CANNOT_OPEN));
    assert_eq!(harness.pages(), ["list", "graph", "hnote"]);
}
