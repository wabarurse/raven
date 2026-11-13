//! Keys that work wherever the focus is.

use crossterm::event::KeyCode;

use super::Target::Command;
use super::{Binding, Chord, Context::Global};

pub const BINDINGS: &[Binding] = &[
    Binding::new(Global, Chord::ctrl('q'), Command("app.quit")).desktop("⌘Q"),
    Binding::new(Global, Chord::ctrl('n'), Command("note.new")).desktop("⌘N"),
    Binding::new(Global, Chord::ctrl('\\'), Command("explorer.toggle")).desktop("⌘\\"),
    // The desktop moves between the explorer and the note with the pointer; a terminal needs a key.
    Binding::new(Global, Chord::key(KeyCode::F(6)), Command("app.focus_next")),
];
