//! Keys of the hnote viewer page: the pages of a handwritten note, view-only (v2 §2). V6
//! replaces this page with the attachment viewer's hnote column; until then these are the v1
//! pane's keys, with `q` / `Esc` back to the list.

use crossterm::event::KeyCode::{Down, End, Enter, Esc, Home, PageDown, PageUp, Up};

use super::Context::Hnote;
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    Binding::new(Hnote, key(Down), Command("hnote.scroll_down")),
    Binding::new(Hnote, Chord::char('j'), Command("hnote.scroll_down")),
    Binding::new(Hnote, key(Up), Command("hnote.scroll_up")),
    Binding::new(Hnote, Chord::char('k'), Command("hnote.scroll_up")),
    Binding::new(Hnote, key(PageDown), Command("hnote.next_page")),
    Binding::new(Hnote, Chord::char(']'), Command("hnote.next_page")),
    Binding::new(Hnote, key(PageUp), Command("hnote.previous_page")),
    Binding::new(Hnote, Chord::char('['), Command("hnote.previous_page")),
    Binding::new(Hnote, key(Home), Command("hnote.first_page")),
    Binding::new(Hnote, key(End), Command("hnote.last_page")),
    Binding::new(Hnote, key(Enter), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('p'), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('o'), Command("hnote.open")),
    Binding::new(Hnote, Chord::char('r'), Command("hnote.retry")),
    Binding::new(Hnote, Chord::char('q'), Command("page.back")),
    Binding::new(Hnote, Chord::char(':'), Command("row.command")),
    Binding::new(Hnote, key(Esc), Command("page.back")),
    Binding::new(Hnote, Chord::char('?'), Command("help.open")),
];
