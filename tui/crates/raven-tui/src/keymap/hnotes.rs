//! Keys of the hnote viewer page: the pages of a handwritten note in a column, view-only (v2
//! §1.5, the "hnote" column of the attachment viewer's keys; V6).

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
    Binding::new(Hnote, Chord::ctrl('d'), Command("hnote.half_down")),
    Binding::new(Hnote, Chord::ctrl('u'), Command("hnote.half_up")),
    Binding::new(Hnote, key(PageDown), Command("hnote.next_page")),
    Binding::new(Hnote, Chord::char(']'), Command("hnote.next_page")),
    Binding::new(Hnote, key(PageUp), Command("hnote.previous_page")),
    Binding::new(Hnote, Chord::char('['), Command("hnote.previous_page")),
    Binding::new(Hnote, key(Home), Command("hnote.first_page")),
    Binding::new(Hnote, Chord::char('g'), Command("hnote.first_page")).after(Chord::char('g')),
    Binding::new(Hnote, key(End), Command("hnote.last_page")),
    Binding::new(Hnote, Chord::char('G'), Command("hnote.go")),
    Binding::new(Hnote, Chord::char('+'), Command("hnote.zoom_in")),
    Binding::new(Hnote, Chord::char('='), Command("hnote.zoom_in")),
    Binding::new(Hnote, Chord::char('-'), Command("hnote.zoom_out")),
    Binding::new(Hnote, Chord::char('0'), Command("hnote.fit_page")),
    Binding::new(Hnote, Chord::char('w'), Command("hnote.fit_width")),
    Binding::normal(Hnote, Chord::char('y'), Command("hnote.copy_picture")).after(Chord::char('y')),
    Binding::new(Hnote, Chord::char(' '), Command("hnote.quick_look")),
    Binding::new(Hnote, key(Enter), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('p'), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('o'), Command("hnote.open")),
    Binding::new(Hnote, Chord::char('F'), Command("hnote.reveal")),
    Binding::new(Hnote, Chord::char('r'), Command("hnote.retry")),
    Binding::new(Hnote, Chord::char('q'), Command("hnote.back")),
    Binding::new(Hnote, Chord::char(':'), Command("row.command")),
    Binding::new(Hnote, key(Esc), Command("hnote.back")),
    Binding::new(Hnote, Chord::char('?'), Command("help.open")),
];
