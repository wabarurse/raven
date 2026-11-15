//! Keys of phase 4 that outlived the vim editor (v2 V5): the formatting chords moved to
//! `editor.rs` (Insert / Visual mode), find is vim's `/`, the view modes are `:set raw`. The find
//! bar (E11) is drawn when something opens it; its keys stay here.

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, Up};

use super::Target::Command;
use super::{Binding, Chord, Context::Find, Legacy};

pub const BINDINGS: &[Binding] = &[
    // The find bar, as `simpleSearchPanel.ts`: Enter next, Shift-Enter previous, Esc closes.
    Binding::new(Find, Chord::key(Enter), Command("find.next")).desktop("Enter"),
    Binding::new(Find, Chord::key(Enter).shift(), Command("find.previous"))
        .legacy(Legacy::Unreachable)
        .desktop("⇧Enter"),
    Binding::new(Find, Chord::key(Down), Command("find.next")),
    Binding::new(Find, Chord::key(Up), Command("find.previous")),
    Binding::new(Find, Chord::key(Esc), Command("find.close")).desktop("Esc"),
    Binding::new(Find, Chord::key(Backspace), Command("find.erase")),
    Binding::new(Find, Chord::ctrl('a'), Command("find.select_all")).desktop("⌘A"),
];
