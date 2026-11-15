//! The graph page's commands (v2 V7, view only): moving the view and the focus, opening a node,
//! the `/` filter. Nothing here changes a note, a node or a link.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::graph::{self, FAST};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "graph.open", title: "the graph", run: graph::open },
    CommandSpec { id: "graph.escape", title: "leave the node, else back", run: graph::escape },
    CommandSpec { id: "graph.pan_left", title: "pan left", run: |app| pan(app, -1.0, 0.0) },
    CommandSpec { id: "graph.pan_right", title: "pan right", run: |app| pan(app, 1.0, 0.0) },
    CommandSpec { id: "graph.pan_up", title: "pan up", run: |app| pan(app, 0.0, -1.0) },
    CommandSpec { id: "graph.pan_down", title: "pan down", run: |app| pan(app, 0.0, 1.0) },
    CommandSpec { id: "graph.pan_left_fast", title: "pan left, faster", run: |app| pan(app, -FAST, 0.0) },
    CommandSpec { id: "graph.pan_right_fast", title: "pan right, faster", run: |app| pan(app, FAST, 0.0) },
    CommandSpec { id: "graph.pan_up_fast", title: "pan up, faster", run: |app| pan(app, 0.0, -FAST) },
    CommandSpec { id: "graph.pan_down_fast", title: "pan down, faster", run: |app| pan(app, 0.0, FAST) },
    CommandSpec { id: "graph.zoom_in", title: "zoom in", run: |app| only(app, |app| graph::zoom(app, 1)) },
    CommandSpec { id: "graph.zoom_out", title: "zoom out", run: |app| only(app, |app| graph::zoom(app, -1)) },
    CommandSpec { id: "graph.recenter", title: "recentre", run: |app| only(app, graph::recenter) },
    CommandSpec {
        id: "graph.focus_next",
        title: "the next node (most links first)",
        run: |app| only(app, |app| graph::focus_step(app, 1)),
    },
    CommandSpec {
        id: "graph.focus_previous",
        title: "the previous node",
        run: |app| only(app, |app| graph::focus_step(app, -1)),
    },
    CommandSpec { id: "graph.focus_left", title: "the node to the left", run: |app| toward(app, -1.0, 0.0) },
    CommandSpec { id: "graph.focus_right", title: "the node to the right", run: |app| toward(app, 1.0, 0.0) },
    CommandSpec { id: "graph.focus_up", title: "the node above", run: |app| toward(app, 0.0, -1.0) },
    CommandSpec { id: "graph.focus_down", title: "the node below", run: |app| toward(app, 0.0, 1.0) },
    CommandSpec { id: "graph.unfocus", title: "leave the node", run: |app| only(app, graph::unfocus) },
    CommandSpec { id: "graph.open_node", title: "open the node", run: graph::open_focused },
    CommandSpec {
        id: "graph.filter",
        title: "dim what does not match (a name, or tag:)",
        run: |app| crate::shell::row::open(app, crate::shell::row::Kind::Search),
    },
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
