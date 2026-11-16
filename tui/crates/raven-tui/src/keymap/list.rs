//! Keys of the list page (v2 §1.2), vim's normal mode. A count before a motion repeats it
//! (`5j`) or names a row (`12G`); `App::on_key` reads it before this table is asked.

use crossterm::event::KeyCode::{Down, End, Enter, Esc, Home, PageDown, PageUp, Right, Tab, Up};

use super::Context::List;
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

const fn c(ch: char) -> Chord {
    Chord::char(ch)
}

pub const BINDINGS: &[Binding] = &[
    Binding::normal(List, c('j'), Command("list.down")),
    Binding::normal(List, key(Down), Command("list.down")),
    Binding::normal(List, c('k'), Command("list.up")),
    Binding::normal(List, key(Up), Command("list.up")),
    Binding::normal(List, c('g'), Command("list.first")).after(c('g')),
    Binding::normal(List, key(Home), Command("list.first")),
    Binding::normal(List, c('G'), Command("list.last")),
    Binding::normal(List, key(End), Command("list.last")),
    Binding::normal(List, Chord::ctrl('d'), Command("list.half_down")),
    Binding::normal(List, Chord::ctrl('u'), Command("list.half_up")),
    Binding::normal(List, Chord::ctrl('f'), Command("list.page_down")),
    Binding::normal(List, key(PageDown), Command("list.page_down")),
    Binding::normal(List, Chord::ctrl('b'), Command("list.page_up")),
    Binding::normal(List, key(PageUp), Command("list.page_up")),
    Binding::normal(List, c('z'), Command("list.scroll_center")).after(c('z')),
    Binding::normal(List, c('t'), Command("list.scroll_top")).after(c('z')),
    Binding::normal(List, c('b'), Command("list.scroll_bottom")).after(c('z')),
    // Date groups fold as vim's folds (owner 2026-11-16: "they should also be collapsible").
    Binding::normal(List, c('a'), Command("list.fold_toggle")).after(c('z')),
    Binding::normal(List, c('c'), Command("list.fold_close")).after(c('z')),
    Binding::normal(List, c('o'), Command("list.fold_open")).after(c('z')),
    Binding::normal(List, c('M'), Command("list.fold_all")).after(c('z')),
    Binding::normal(List, c('R'), Command("list.unfold_all")).after(c('z')),
    Binding::normal(List, key(Enter), Command("list.open")),
    Binding::normal(List, c(' '), Command("hnote.quick_look_row")),
    Binding::normal(List, c('l'), Command("list.open")),
    Binding::normal(List, key(Right), Command("list.open")),
    Binding::normal(List, key(Tab), Command("list.toggle")),
    Binding::normal(List, c('/'), Command("row.search")),
    Binding::normal(List, c('n'), Command("list.next_hit")),
    Binding::normal(List, c('N'), Command("list.previous_hit")),
    Binding::normal(List, c('A'), Command("note.new")),
    Binding::normal(List, c('d'), Command("list.trash")).after(c('d')),
    Binding::normal(List, c('u'), Command("list.undo_trash")),
    Binding::normal(List, c('y'), Command("list.copy_link")).after(c('y')),
    Binding::normal(List, c('M'), Command("graph.open")),
    Binding::normal(List, c('S'), Command("note.share")),
    Binding::normal(List, c(':'), Command("row.command")),
    Binding::normal(List, c('q'), Command("list.quit")),
    Binding::normal(List, c('Z'), Command("list.quit")).after(c('Z')),
    Binding::normal(List, key(Esc), Command("list.clear")),
    Binding::normal(List, c('?'), Command("help.open")),
];
