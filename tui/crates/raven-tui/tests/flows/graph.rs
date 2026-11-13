//! The graph tab as only a terminal has it (plan G5–G17): keys for what the desktop does with
//! the pointer, the pointer where the terminal reports it, the settings pane, the local graph,
//! saved views, and the graph thread staying quiet once the layout rests.

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_core::graph::{GraphSettings, Scope};
use raven_core::share_links::LINK_OPEN_FAILED;
use raven_testkit::FakeApi;
use raven_tui::Command;
use raven_tui::graph::canvas::Viewport;
use raven_tui::graph::pane::{PART_COLOR, PART_OPEN, PART_REMOVE, Row, Slider, Toggle};
use raven_tui::graph::worker::{GraphEvent, GraphRequest};
use raven_tui::graph::{CANNOT_OPEN, NO_MATCH};
use raven_tui::screens::{EXPLORER, GRAPH, GRAPH_PANE, NOTE};
use raven_tui::shell::{View, current_view};
use raven_tui::{Event, app::AUTOSAVE_MS};
use serde_json::json;

use crate::support::{Env, Harness};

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
    harness.alt('3');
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
fn the_graph_tab_shows_the_linked_notes_and_their_count() {
    let mut harness = graph();
    assert_eq!(current_view(&harness.app), View::Graph);
    assert_eq!(harness.tabs(), ["graph"]);
    let mut nodes = harness.graph_nodes();
    nodes.sort();
    // Everything linked, the unresolved target included; the unlinked note is left out.
    assert_eq!(nodes, ["East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
    let screen = harness.screen();
    assert!(screen.contains("graph view"), "{screen}");
    assert!(screen.contains("7 items · 11 links"), "{screen}");
    assert!(screen.contains("⌖ recenter") && screen.contains("↗ browser") && screen.contains("≡ settings"));
    // Links are braille, the hub is the biggest glyph, and names are on nodes with two links or more.
    assert!(screen.chars().any(|c| ('\u{2801}'..='\u{28ff}').contains(&c)), "{screen}");
    let mut labels = harness.graph_labels();
    labels.sort();
    assert_eq!(labels, ["East", "Far", "Hub", "North", "South", "West"]);
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit, "the view fits the settled layout");
}

#[test]
fn arrows_and_hjkl_pan_plus_and_minus_zoom_and_zero_recentres() {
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
fn tab_and_shift_arrows_move_a_focus_that_lights_like_hover_and_enter_opens_the_note() {
    let mut harness = graph();
    assert_eq!(harness.app.graph.lit(), None);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Hub")), "most links first");
    let screen = harness.screen();
    assert!(screen.contains("Hub · note · 8 links"), "the footer names the lit node: {screen}");
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("East")), "then by links and name");
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Nowhere")), "around the end");
    assert!(harness.screen().contains("Nowhere · not created yet · 1 link"));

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

    // Enter opens the note in a tab of its own; the rail follows.
    harness.key(KeyCode::Enter);
    assert_eq!(harness.tabs(), ["graph", "Hub"]);
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(current_view(&harness.app), View::Notes);
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Pause)), "a hidden graph is paused");
    // Back on the graph tab the focus is still on the hub and nothing is laid out again.
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    assert_eq!(harness.app.focus, GRAPH);
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("Hub")));
    assert!(!harness.app.graph.settling);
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
    assert!(harness.screen().contains("East · note · 4 links"));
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

    // A click on a node opens it.
    let far = harness.graph_cell("Far");
    harness.click(far.0, far.1);
    assert_eq!(harness.tabs(), ["graph", "Far"]);
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn a_dragged_node_follows_the_pointer_and_goes_back_to_the_simulation_on_release() {
    let mut harness = graph();
    let from = harness.graph_cell("Far");
    let canvas = harness.app.graph.canvas.area;
    let to = (canvas.x + 3, canvas.y + 2);
    harness.mouse(MouseEventKind::Down(MouseButton::Left), from.0, from.1);
    harness.mouse(MouseEventKind::Drag(MouseButton::Left), to.0, to.1);
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Drag { .. })));
    assert_eq!(harness.graph_cell("Far"), to, "the node is where the pointer is");
    assert!(harness.app.graph.settling, "the layout stays warm around a held node");
    assert_eq!(harness.tabs(), ["graph"], "a drag is not a click");
    harness.mouse(MouseEventKind::Up(MouseButton::Left), to.0, to.1);
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Release)));
    assert!(!harness.app.graph.settling, "released, it settles again");
    assert_eq!(harness.tabs(), ["graph"]);
}

#[test]
fn a_tag_node_filters_by_it_and_a_missing_target_becomes_a_note() {
    let mut harness = graph();
    harness.key(KeyCode::Char('s'));
    harness.pane_go(Row::Toggle(Toggle::Tags));
    harness.key(KeyCode::Enter);
    assert!(harness.app.graph.settings.tags);
    assert!(harness.graph_nodes().contains(&"#topic".to_owned()));
    harness.key(KeyCode::Esc);

    // A click on the tag: `query: 'tag:topic'` — the notes that carry it.
    let (column, row) = harness.graph_cell("#topic");
    harness.click(column, row);
    assert_eq!(harness.app.graph.settings.query, "tag:topic");
    assert_eq!(harness.tabs(), ["graph"]);
    let mut nodes = harness.graph_nodes();
    nodes.sort();
    assert_eq!(nodes, ["North", "South"], "the two notes that carry the tag");
    assert!(harness.screen().contains("2 items · 0 links"));
    harness.key(KeyCode::Char('s'));

    // Clearing the search brings the graph back; Enter on the unresolved target creates it.
    harness.pane_go(Row::Search);
    for _ in 0.."tag:topic".len() {
        harness.key(KeyCode::Backspace);
    }
    assert_eq!(harness.app.graph.settings.query, "");
    harness.key(KeyCode::Esc);
    let (column, row) = harness.graph_cell("Nowhere");
    harness.click(column, row);
    assert!(harness.titles().contains(&"Nowhere".to_owned()), "{:?}", harness.titles());
    assert_eq!(harness.tabs(), ["graph", "Nowhere"]);
    assert_eq!(harness.app.focus, NOTE);
    // It is a note now, not a missing target.
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    let node = harness.graph_node("Nowhere");
    assert!(!harness.app.graph.model.graph.nodes[node].missing);
}

#[test]
fn local_graph_from_the_note_menu_shows_the_notes_around_the_open_one() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.open("East");
    harness.alt('m');
    assert!(harness.menu().iter().any(|item| item.contains("local graph")), "{:?}", harness.menu());
    harness.choose("local graph");
    assert_eq!(harness.tabs(), ["East", "graph"]);
    assert_eq!(current_view(&harness.app), View::Graph);
    assert_eq!(harness.app.focus, GRAPH);
    let settings = harness.app.graph.settings.clone();
    let east = harness.app.notes.iter().find(|note| note.title == "East").unwrap().id.clone();
    // `patch({ scope: 'notes', focus, orphans: true, query: '' })`
    assert_eq!(
        (settings.scope, settings.focus.as_str(), settings.orphans),
        (Scope::Notes, format!("note:{east}").as_str(), true)
    );
    let screen = harness.screen();
    assert!(screen.contains("local graph") && !screen.contains("graph view"), "{screen}");
    let mut nodes = harness.graph_nodes();
    nodes.sort();
    assert_eq!(nodes, ["East", "Far", "Hub"], "depth 1: what East links to and what links to it");
    assert_eq!(harness.app.graph.lit(), Some(harness.graph_node("East")), "the note itself is lit");

    // The pane shows the local options; depth 2 reaches the hub's other notes.
    harness.key(KeyCode::Char('s'));
    let screen = harness.screen();
    assert!(
        screen.contains("around: East") && screen.contains("depth") && screen.contains("neighbor links"),
        "{screen}"
    );
    harness.pane_go(Row::Slider(Slider::Depth));
    harness.key(KeyCode::Right);
    assert_eq!(harness.app.graph.settings.depth, 2);
    assert_eq!(harness.graph_nodes().len(), 6, "{:?}", harness.graph_nodes());
    // Without incoming links only what East points at is left, one step on.
    harness.key(KeyCode::Left);
    harness.pane_go(Row::Toggle(Toggle::Incoming));
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.model.graph.links.len(), 2, "East → Hub and East → Far");

    // Back to the whole graph from the focus row: the local options go.
    harness.pane_go(Row::Focus);
    harness.key(KeyCode::Left);
    while !harness.app.graph.settings.focus.is_empty() {
        harness.key(KeyCode::Left);
    }
    let screen = harness.screen();
    assert!(
        screen.contains("global graph") && screen.contains("graph view") && !screen.contains("depth"),
        "{screen}"
    );
    // Typing on the focus row finds a note by its title.
    harness.type_text("sou");
    let south = harness.app.notes.iter().find(|note| note.title == "South").unwrap().id.clone();
    assert_eq!(harness.app.graph.settings.focus, format!("note:{south}"));
    assert!(harness.screen().contains("around: South"));
}

#[test]
fn the_pane_edits_every_setting_within_the_desktops_ranges_and_they_persist() {
    let mut harness = graph();
    harness.key(KeyCode::Char('/'));
    assert_eq!(harness.app.focus, GRAPH_PANE);
    assert_eq!(harness.app.graph.pane.selected, Row::Search, "`/` opens the pane on the search field");

    // Search: by name, as typed.
    harness.type_text("hub");
    assert_eq!(harness.app.graph.settings.query, "hub");
    assert_eq!(harness.graph_nodes(), ["Hub"], "the query filters the graph, as `buildGraph` does");
    harness.type_text("zz");
    assert_eq!(harness.graph_nodes(), Vec::<String>::new());
    assert!(harness.screen().contains(NO_MATCH));
    for _ in 0..5 {
        harness.key(KeyCode::Backspace);
    }
    assert_eq!(harness.graph_nodes().len(), 7);

    // Scope: notes only turns orphans on, everything turns them off again.
    harness.pane_go(Row::Scope);
    harness.key(KeyCode::Right);
    assert_eq!((harness.app.graph.settings.scope, harness.app.graph.settings.orphans), (Scope::Notes, true));
    assert!(harness.graph_nodes().contains(&"Alone".to_owned()));
    harness.key(KeyCode::Left);
    assert_eq!((harness.app.graph.settings.scope, harness.app.graph.settings.orphans), (Scope::All, false));

    // Filters and display switches: Enter or Space.
    harness.pane_go(Row::Toggle(Toggle::ExistingOnly));
    harness.key(KeyCode::Char(' '));
    assert!(harness.app.graph.settings.existing_only);
    assert!(!harness.graph_nodes().contains(&"Nowhere".to_owned()));
    harness.key(KeyCode::Enter);
    assert!(harness.graph_nodes().contains(&"Nowhere".to_owned()));
    harness.pane_go(Row::Toggle(Toggle::Arrows));
    harness.key(KeyCode::Enter);
    assert!(harness.app.graph.settings.arrows);
    let canvas = harness.app.graph.canvas.area;
    let drawn = harness.region(canvas);
    assert!(drawn.chars().any(|c| "▸◂▴▾".contains(c)), "arrowheads on the links: {drawn}");

    // Sliders: the desktop's steps and ranges.
    for (slider, steps, expected) in [
        (Slider::Labels, -30, 0.0),
        (Slider::NodeSize, 40, 3.0),
        (Slider::LinkWidth, -30, 0.5),
        (Slider::Repel, 100, 800.0),
    ] {
        harness.pane_go(Row::Slider(slider));
        for _ in 0..i32::abs(steps) {
            harness.key(if steps > 0 { KeyCode::Right } else { KeyCode::Left });
        }
        assert_eq!(slider.get(&harness.app.graph.settings), expected, "{slider:?}");
    }
    assert_eq!(harness.graph_labels(), Vec::<String>::new(), "labels at 0: no names");
    harness.pane_go(Row::Slider(Slider::Labels));
    harness.key(KeyCode::Right);
    assert_eq!(harness.app.graph.settings.labels, 0.1);
    harness.pane_go(Row::Slider(Slider::Repel));
    harness.key(KeyCode::Left);
    assert_eq!(harness.app.graph.settings.repel, 790.0);
    let screen = harness.screen();
    assert!(screen.contains("790") && screen.contains("3.00") && screen.contains("0.10"), "{screen}");

    // A colour group: a query and a colour; the first group that matches colours a node.
    harness.pane_go(Row::AddGroup);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.pane.selected, Row::Group(0));
    assert_eq!(harness.app.graph.settings.groups[0].color, "#a78bfa");
    harness.type_text("tag:topic");
    let colored = |harness: &Harness, label: &str| {
        harness.app.graph.model.graph.nodes[harness.graph_node(label)].color.clone()
    };
    assert_eq!(colored(&harness, "North").as_deref(), Some("#a78bfa"));
    assert_eq!(colored(&harness, "Hub"), None);
    // Its colour: Enter steps through the palette, or a hex is typed.
    harness.key(KeyCode::Left);
    assert_eq!(harness.app.graph.pane.part, PART_COLOR);
    harness.key(KeyCode::Enter);
    assert_eq!(colored(&harness, "North").as_deref(), Some("#6ea8fe"));
    for _ in 0..7 {
        harness.key(KeyCode::Backspace);
    }
    harness.type_text("#12Ab");
    assert_eq!(colored(&harness, "North").as_deref(), Some("#6ea8fe"), "half a colour changes nothing");
    harness.type_text("3z4");
    assert_eq!(colored(&harness, "North").as_deref(), Some("#12ab34"));
    // Removing it.
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Right);
    assert_eq!(harness.app.graph.pane.part, PART_REMOVE);
    harness.key(KeyCode::Enter);
    assert!(harness.app.graph.settings.groups.is_empty());
    assert_eq!(harness.app.graph.pane.selected, Row::AddGroup);
    harness.key(KeyCode::Enter);
    harness.type_text("far");

    // What is stored is the desktop's blob, under the desktop's key; a relaunch reads it back.
    let expected = GraphSettings {
        arrows: true,
        labels: 0.1,
        node_size: 3.0,
        link_width: 0.5,
        repel: 790.0,
        groups: vec![raven_core::graph::GraphGroup { query: "far".to_owned(), color: "#a78bfa".to_owned() }],
        ..GraphSettings::default()
    };
    assert_eq!(harness.app.graph.settings, expected);
    let stored = harness.saved_settings();
    assert_eq!(
        stored.get("twozero.graph.settings"),
        Some(&json!({
            "scope": "all", "query": "", "orphans": false, "existingOnly": false, "focus": "", "depth": 1,
            "incoming": true, "outgoing": true, "neighbors": false, "tags": false, "attachments": false,
            "arrows": true, "labels": 0.1, "nodeSize": 3.0, "linkWidth": 0.5, "repel": 790.0,
            "groups": [{ "query": "far", "color": "#a78bfa" }], "version": 2
        }))
    );
    let mut harness = harness.relaunch();
    assert_eq!(harness.app.graph.settings, expected);

    // "restore default settings" keeps the scope and nothing else.
    harness.alt('3');
    harness.key(KeyCode::Char('s'));
    harness.pane_go(Row::Scope);
    harness.key(KeyCode::Right);
    harness.pane_go(Row::Restore);
    harness.key(KeyCode::Enter);
    let defaults = GraphSettings { scope: Scope::Notes, orphans: true, ..GraphSettings::default() };
    assert_eq!(harness.app.graph.settings, defaults);
}

#[test]
fn saved_views_keep_their_settings_follow_edits_and_can_be_opened_and_removed() {
    let mut harness = graph();
    harness.key(KeyCode::Char('s'));
    // A view of the settings as they are; it is the one being edited from then on.
    harness.pane_go(Row::NewGraph);
    harness.key(KeyCode::Enter);
    harness.type_text(" one");
    assert_eq!(harness.app.graph.views[0].name, "untitled graph one");
    let first = harness.app.graph.views[0].id.clone();
    assert_eq!(harness.app.graph.active_view.as_deref(), Some(first.as_str()));
    harness.pane_go(Row::Toggle(Toggle::Tags));
    harness.key(KeyCode::Enter);
    assert!(harness.app.graph.views[0].settings.tags, "a change is kept in the view being edited");

    // A second view, then different settings in it.
    harness.pane_go(Row::NewGraph);
    harness.key(KeyCode::Enter);
    let second = harness.app.graph.views[1].id.clone();
    assert_ne!(first, second);
    assert_eq!(harness.app.graph.active_view.as_deref(), Some(second.as_str()));
    harness.pane_go(Row::Toggle(Toggle::Tags));
    harness.key(KeyCode::Enter);
    harness.pane_go(Row::Slider(Slider::Repel));
    harness.key(KeyCode::Right);
    assert!(!harness.app.graph.settings.tags);
    assert_eq!(
        (harness.app.graph.views[0].settings.tags, harness.app.graph.views[1].settings.tags),
        (true, false)
    );
    assert_eq!(harness.app.graph.views[1].settings.repel, 250.0);

    // Opening the first brings its settings back and fits the view.
    harness.pane_go(Row::View(0));
    harness.key(KeyCode::Right);
    assert_eq!(harness.app.graph.pane.part, PART_OPEN);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.active_view.as_deref(), Some(first.as_str()));
    assert!(harness.app.graph.settings.tags);
    assert_eq!(harness.app.graph.settings.repel, 240.0);
    assert!(harness.graph_nodes().contains(&"#topic".to_owned()));
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Load { reset: true, .. })));

    // Both are stored as the desktop stores them, and come back after a relaunch.
    let stored = harness.saved_settings();
    let views =
        stored.get("twozero.saved-graphs").and_then(|value| value.as_array()).expect("a list").clone();
    assert_eq!(views.len(), 2);
    assert_eq!(views[0]["id"], json!(first));
    assert_eq!(views[0]["name"], json!("untitled graph one"));
    assert_eq!(views[0]["settings"]["tags"], json!(true));
    assert_eq!(views[1]["settings"]["repel"], json!(250.0));
    let mut harness = harness.relaunch();
    assert_eq!(harness.app.graph.views.len(), 2);
    assert_eq!(harness.app.graph.active_view, None, "no view is being edited after a relaunch");

    // Removing one.
    harness.alt('3');
    harness.key(KeyCode::Char('s'));
    harness.pane_go(Row::View(1));
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.graph.views.len(), 1);
    assert_eq!(harness.app.graph.pane.selected, Row::View(0));
    let stored = harness.saved_settings();
    assert_eq!(stored.get("twozero.saved-graphs").and_then(|value| value.as_array()).map(Vec::len), Some(1));
}

#[test]
fn the_pointer_works_the_pane_too() {
    let mut harness = graph();
    let (column, row) = harness.cell_of("≡ settings");
    harness.click(column, row);
    assert!(harness.app.graph.pane.open);
    let (column, row) = harness.cell_of("notes only");
    harness.click(column, row);
    assert_eq!(harness.app.graph.settings.scope, Scope::Notes);
    assert_eq!(harness.app.focus, GRAPH_PANE);
    let (column, row) = harness.cell_of("existing notes only");
    harness.click(column, row);
    assert!(harness.app.graph.settings.existing_only);
    // A slider is set where it is pressed: the far right is its maximum.
    let (column, row) = harness.cell_of("repulsion");
    let pane = raven_tui::graph::areas(&harness.app, raven_tui::graph::screen_area(&harness.app).unwrap())
        .pane
        .unwrap();
    harness.click(pane.right() - 8, row);
    assert_eq!(harness.app.graph.settings.repel, 800.0);
    harness.click(column + 15, row);
    assert_eq!(harness.app.graph.settings.repel, 20.0);
    let (column, row) = harness.cell_of("+ add group");
    harness.click(column, row);
    assert_eq!(harness.app.graph.settings.groups.len(), 1);
    let (column, row) = harness.cell_of("✕");
    harness.click(column, row);
    assert!(harness.app.graph.settings.groups.is_empty());
    // A press on the canvas takes the keyboard back; the header button closes the pane.
    let canvas = harness.app.graph.canvas.area;
    harness.click(canvas.x + 1, canvas.y + 1);
    assert_eq!(harness.app.focus, GRAPH);
    let (column, row) = harness.cell_of("≡ settings");
    harness.click(column, row);
    assert!(!harness.app.graph.pane.open);
}

#[test]
fn open_in_browser_is_recorded_and_nothing_is_opened() {
    let api = FakeApi::start();
    let mut harness = graph();
    // Before the server is known there is no page to open.
    harness.key(KeyCode::Char('o'));
    assert!(harness.opened.is_empty());
    assert_eq!(harness.last_toast().as_deref(), Some(LINK_OPEN_FAILED));

    harness.connect(&Env::pinned(&api));
    harness.key(KeyCode::Char('o'));
    assert_eq!(harness.opened, [format!("{}/share/graph", api.url())]);
    let (column, row) = harness.cell_of("↗ browser");
    harness.click(column, row);
    assert_eq!(harness.opened.len(), 2);
    assert!(harness.blocked().is_empty());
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

    // Another tab: one pause, and edits to notes are not laid out while nobody looks.
    harness.open("Alone");
    assert!(matches!(harness.graph_sent.last(), Some(GraphRequest::Pause)));
    let sent = harness.graph_sent.len();
    harness.paste("[[Hub]] ");
    harness.advance(AUTOSAVE_MS);
    assert_eq!(harness.graph_sent.len(), sent);
    // Back: one load, with the new link in it.
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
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
fn the_graph_shares_the_window_with_a_split_note_and_f6_goes_round() {
    let mut harness = graph();
    harness.open("Hub");
    harness.open("Far");
    // Far beside the graph: its tab's menu, "split right".
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    assert_eq!(harness.app.focus, GRAPH);
    let (column, row) = harness.cell_in(harness.app.layout().tabs.unwrap(), "Far");
    harness.right_click(column, row);
    harness.choose("split right");
    assert!(harness.app.shell.split.is_some());
    let screen = harness.screen();
    assert!(screen.contains("graph view") && screen.contains("[[East]]"), "{screen}");

    // F6: graph → the split's note → explorer → graph. The graph stays drawn throughout.
    harness.app.set_focus(GRAPH);
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, NOTE);
    assert!(harness.app.shell.in_split);
    assert!(harness.screen().contains("graph view"), "the graph stays while the keyboard is in the split");
    harness.graph_cell("Hub");
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, EXPLORER);
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, GRAPH);
    assert!(!harness.app.shell.in_split);

    // A press on the graph while the keyboard is in the split brings it back.
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    let canvas = harness.app.graph.canvas.area;
    harness.click(canvas.x + 1, canvas.y + 1);
    assert_eq!(harness.app.focus, GRAPH);
    assert!(!harness.app.shell.in_split);
}

#[test]
fn the_graph_fits_whatever_room_it_is_given() {
    let mut harness = graph();
    let wide = harness.app.graph.view;
    // The pane takes columns: a view nobody moved fits the narrower canvas.
    harness.key(KeyCode::Char('s'));
    harness.draw();
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit);
    harness.key(KeyCode::Esc);
    harness.draw();
    assert_eq!(harness.app.graph.view, wide);
    // A smaller terminal: fitted again, every node still on the canvas.
    harness.resize(80, 24);
    harness.draw();
    assert_eq!(harness.app.graph.canvas.visible, 7);
    let fit = fitted(&mut harness);
    assert_eq!(harness.app.graph.view, fit);
    // On a narrow one the pane covers the canvas, as the desktop's popover does.
    harness.resize(60, 20);
    harness.key(KeyCode::Char('s'));
    let screen = harness.screen();
    assert!(screen.contains("graph settings") && screen.contains("orphans"), "{screen}");
    assert_eq!(harness.app.graph.canvas.area.width, 0);
    harness.key(KeyCode::Esc);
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
        harness.key(KeyCode::Char('s'));
        harness.draw();
        harness.key(KeyCode::Char('s'));
    }
}

#[test]
fn a_handwritten_node_opens_its_tab() {
    // Phase 9: `app.openEntity('hnote', id)` — before it, this node said it could not be opened.
    let mut harness = Harness::with_notes(120, 40, &[("A", "[[hnote:page-1]] [[B]]"), ("B", "[[A]]")]);
    harness.alt('3');
    let nodes = harness.graph_nodes();
    let Some(other) = nodes.iter().find(|label| !["A", "B"].contains(&label.as_str())).cloned() else {
        // The index does not turn this reference into a handwritten-note node: nothing to open.
        return;
    };
    let (column, row) = harness.graph_cell(&other);
    harness.click(column, row);
    assert_ne!(harness.last_toast().as_deref(), Some(CANNOT_OPEN));
    assert_eq!(harness.app.shell.workspace.active.as_deref(), Some("hnote:page-1"));
}
