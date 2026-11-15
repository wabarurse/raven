//! Keys of the graph tab (phase 7). The desktop's graph is driven by the pointer; these are
//! its keyboard forms (plan G5–G7, G15): arrows or `hjkl` pan, `+` `-` zoom, `0` recentres,
//! Tab and Shift-arrows move a focus that lights a node as hovering does, Enter opens it and
//! `y` copies its link.

use crossterm::event::KeyCode::{BackTab, Backspace, Down, Enter, Esc, Left, Right, Tab, Up};

use super::Target::Command;
use super::{Binding, Chord, Context::Graph, Context::GraphPane};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    Binding::new(Graph, key(Left), Command("graph.pan_left")),
    Binding::new(Graph, key(Right), Command("graph.pan_right")),
    Binding::new(Graph, key(Up), Command("graph.pan_up")),
    Binding::new(Graph, key(Down), Command("graph.pan_down")),
    Binding::new(Graph, Chord::char('h'), Command("graph.pan_left")),
    Binding::new(Graph, Chord::char('l'), Command("graph.pan_right")),
    Binding::new(Graph, Chord::char('k'), Command("graph.pan_up")),
    Binding::new(Graph, Chord::char('j'), Command("graph.pan_down")),
    Binding::new(Graph, Chord::char('+'), Command("graph.zoom_in")),
    // `+` without Shift on most layouts.
    Binding::new(Graph, Chord::char('='), Command("graph.zoom_in")),
    Binding::new(Graph, Chord::char('-'), Command("graph.zoom_out")),
    Binding::new(Graph, Chord::char('0'), Command("graph.recenter")),
    Binding::new(Graph, key(Tab), Command("graph.focus_next")),
    Binding::new(Graph, key(BackTab), Command("graph.focus_previous")),
    Binding::new(Graph, key(Left).shift(), Command("graph.focus_left")),
    Binding::new(Graph, key(Right).shift(), Command("graph.focus_right")),
    Binding::new(Graph, key(Up).shift(), Command("graph.focus_up")),
    Binding::new(Graph, key(Down).shift(), Command("graph.focus_down")),
    Binding::new(Graph, key(Enter), Command("graph.open_node")),
    Binding::new(Graph, Chord::char('y'), Command("graph.copy_link")),
    Binding::new(Graph, Chord::char('o'), Command("graph.open_in_browser")),
    Binding::new(Graph, Chord::char('s'), Command("graph.settings")),
    Binding::new(Graph, Chord::char('/'), Command("graph.search")),
    // Esc lets go of a focused node, then goes back to the list (v2 §1.4); `q` goes back.
    Binding::new(Graph, key(Esc), Command("graph.escape")),
    Binding::new(Graph, Chord::char('q'), Command("page.back")),
    Binding::new(Graph, Chord::char(':'), Command("row.command")),
    Binding::new(Graph, Chord::char('?'), Command("help.open")),
    // The settings pane: letters are text there, so only named keys.
    Binding::new(GraphPane, key(Up), Command("graph.pane_up")),
    Binding::new(GraphPane, key(Down), Command("graph.pane_down")),
    Binding::new(GraphPane, key(Left), Command("graph.pane_left")),
    Binding::new(GraphPane, key(Right), Command("graph.pane_right")),
    Binding::new(GraphPane, key(Enter), Command("graph.pane_activate")),
    Binding::new(GraphPane, key(Backspace), Command("graph.pane_erase")),
    Binding::new(GraphPane, key(Esc), Command("graph.pane_close")),
    Binding::new(GraphPane, key(Tab), Command("graph.pane_leave")),
];
