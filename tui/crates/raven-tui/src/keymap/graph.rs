//! Keys of the graph page, view only (v2 §1.4): `h j k l` / arrows pan, `H J K L` pan faster,
//! `+` `=` / `-` zoom, `0` recentres, Tab / Shift-Tab (or `n` / `N`) move a focus from node to
//! node by degree (Shift-arrows: the nearest node that way), `/` dims what does not match,
//! Enter opens the focused node, `q` / `Esc` go back, `?` lists these.

use crossterm::event::KeyCode::{BackTab, Down, Enter, Esc, Left, Right, Tab, Up};

use super::Target::Command;
use super::{Binding, Chord, Context::Graph};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

const fn c(ch: char) -> Chord {
    Chord::char(ch)
}

pub const BINDINGS: &[Binding] = &[
    Binding::new(Graph, c('h'), Command("graph.pan_left")),
    Binding::new(Graph, key(Left), Command("graph.pan_left")),
    Binding::new(Graph, c('j'), Command("graph.pan_down")),
    Binding::new(Graph, key(Down), Command("graph.pan_down")),
    Binding::new(Graph, c('k'), Command("graph.pan_up")),
    Binding::new(Graph, key(Up), Command("graph.pan_up")),
    Binding::new(Graph, c('l'), Command("graph.pan_right")),
    Binding::new(Graph, key(Right), Command("graph.pan_right")),
    Binding::new(Graph, c('H'), Command("graph.pan_left_fast")),
    Binding::new(Graph, c('J'), Command("graph.pan_down_fast")),
    Binding::new(Graph, c('K'), Command("graph.pan_up_fast")),
    Binding::new(Graph, c('L'), Command("graph.pan_right_fast")),
    Binding::new(Graph, c('+'), Command("graph.zoom_in")),
    // `=` is `+` without Shift on most keyboards.
    Binding::new(Graph, c('='), Command("graph.zoom_in")),
    Binding::new(Graph, c('-'), Command("graph.zoom_out")),
    Binding::new(Graph, c('0'), Command("graph.recenter")),
    Binding::new(Graph, key(Tab), Command("graph.focus_next")),
    Binding::new(Graph, c('n'), Command("graph.focus_next")),
    Binding::new(Graph, key(BackTab), Command("graph.focus_previous")),
    Binding::new(Graph, c('N'), Command("graph.focus_previous")),
    Binding::new(Graph, key(Left).shift(), Command("graph.focus_left")),
    Binding::new(Graph, key(Right).shift(), Command("graph.focus_right")),
    Binding::new(Graph, key(Up).shift(), Command("graph.focus_up")),
    Binding::new(Graph, key(Down).shift(), Command("graph.focus_down")),
    Binding::new(Graph, key(Enter), Command("graph.open_node")),
    Binding::new(Graph, c('/'), Command("graph.filter")),
    // Esc lets go of a focused node first, then goes back.
    Binding::new(Graph, key(Esc), Command("graph.escape")),
    Binding::new(Graph, c('q'), Command("page.back")),
    Binding::new(Graph, c(':'), Command("row.command")),
    Binding::new(Graph, c('?'), Command("help.open")),
];
