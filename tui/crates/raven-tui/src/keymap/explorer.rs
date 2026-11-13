//! Keys of the note list.

use crossterm::event::KeyCode;

use super::Target::Command;
use super::{Binding, Chord, Context::Explorer};

pub const BINDINGS: &[Binding] = &[
    Binding::new(Explorer, Chord::key(KeyCode::Up), Command("explorer.up")),
    Binding::new(Explorer, Chord::key(KeyCode::Down), Command("explorer.down")),
    Binding::new(Explorer, Chord::key(KeyCode::Home), Command("explorer.first")),
    Binding::new(Explorer, Chord::key(KeyCode::End), Command("explorer.last")),
    Binding::new(Explorer, Chord::key(KeyCode::PageUp), Command("explorer.page_up")),
    Binding::new(Explorer, Chord::key(KeyCode::PageDown), Command("explorer.page_down")),
    Binding::new(Explorer, Chord::key(KeyCode::Enter), Command("explorer.open")),
    Binding::new(Explorer, Chord::key(KeyCode::Right), Command("explorer.open")),
    // The header's "+" button, from the keyboard.
    Binding::new(Explorer, Chord::char('+'), Command("note.new")),
];
