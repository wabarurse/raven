//! Commands of the graph tab (phase 7): the canvas and its settings pane.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::graph::{self, pane};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "graph.local", title: "local graph", run: graph::local },
    CommandSpec { id: "graph.pan_left", title: "pan left", run: |app| pan(app, -1.0, 0.0) },
    CommandSpec { id: "graph.pan_right", title: "pan right", run: |app| pan(app, 1.0, 0.0) },
    CommandSpec { id: "graph.pan_up", title: "pan up", run: |app| pan(app, 0.0, -1.0) },
    CommandSpec { id: "graph.pan_down", title: "pan down", run: |app| pan(app, 0.0, 1.0) },
    CommandSpec { id: "graph.zoom_in", title: "zoom in", run: |app| only(app, |app| graph::zoom(app, 1)) },
    CommandSpec { id: "graph.zoom_out", title: "zoom out", run: |app| only(app, |app| graph::zoom(app, -1)) },
    CommandSpec { id: "graph.recenter", title: "recenter", run: |app| only(app, graph::recenter) },
    CommandSpec {
        id: "graph.focus_next",
        title: "next node",
        run: |app| only(app, |app| graph::focus_step(app, 1)),
    },
    CommandSpec {
        id: "graph.focus_previous",
        title: "previous node",
        run: |app| only(app, |app| graph::focus_step(app, -1)),
    },
    CommandSpec { id: "graph.focus_left", title: "the node to the left", run: |app| toward(app, -1.0, 0.0) },
    CommandSpec { id: "graph.focus_right", title: "the node to the right", run: |app| toward(app, 1.0, 0.0) },
    CommandSpec { id: "graph.focus_up", title: "the node above", run: |app| toward(app, 0.0, -1.0) },
    CommandSpec { id: "graph.focus_down", title: "the node below", run: |app| toward(app, 0.0, 1.0) },
    CommandSpec { id: "graph.unfocus", title: "leave the node", run: |app| only(app, graph::unfocus) },
    CommandSpec { id: "graph.open_node", title: "open the node", run: graph::open_focused },
    CommandSpec { id: "graph.copy_link", title: "copy link", run: graph::copy_link },
    CommandSpec {
        id: "graph.node_menu",
        title: "actions for the node",
        run: |app| only(app, graph::focused_menu),
    },
    CommandSpec { id: "graph.open_in_browser", title: "open in browser", run: graph::open_in_browser },
    CommandSpec { id: "graph.settings", title: "graph settings", run: |app| only(app, graph::toggle_pane) },
    CommandSpec { id: "graph.search", title: "search graph", run: |app| only(app, graph::search) },
    CommandSpec {
        id: "graph.pane_up",
        title: "previous option",
        run: |app| only(app, |app| pane::step(app, -1)),
    },
    CommandSpec {
        id: "graph.pane_down",
        title: "next option",
        run: |app| only(app, |app| pane::step(app, 1)),
    },
    CommandSpec {
        id: "graph.pane_left",
        title: "lower, or the part to the left",
        run: |app| only(app, |app| pane::side(app, -1)),
    },
    CommandSpec {
        id: "graph.pane_right",
        title: "raise, or the part to the right",
        run: |app| only(app, |app| pane::side(app, 1)),
    },
    CommandSpec { id: "graph.pane_activate", title: "switch or press", run: pane::activate },
    CommandSpec { id: "graph.pane_erase", title: "erase", run: |app| only(app, pane::erase) },
    CommandSpec { id: "graph.pane_close", title: "close graph settings", run: |app| only(app, pane::close) },
    CommandSpec { id: "graph.pane_leave", title: "back to the graph", run: |app| only(app, pane::leave) },
];

/// A command that changes the app and asks for nothing outside it.
fn only(app: &mut App, change: impl FnOnce(&mut App)) -> Vec<Command> {
    change(app);
    Vec::new()
}

fn pan(app: &mut App, columns: f32, rows: f32) -> Vec<Command> {
    only(app, |app| graph::pan(app, columns, rows))
}

fn toward(app: &mut App, dx: f32, dy: f32) -> Vec<Command> {
    only(app, |app| graph::focus_toward(app, dx, dy))
}
