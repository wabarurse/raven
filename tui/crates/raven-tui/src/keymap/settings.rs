//! Keys of the settings screen and of sync.

use crossterm::event::KeyCode;

use super::Context::{Global, Settings};
use super::Target::Command;
use super::{Binding, Chord};

pub const BINDINGS: &[Binding] = &[
    // The explorer footer's two buttons, from the keyboard: the desktop has them only for the pointer.
    Binding::new(Global, Chord::char(',').alt(), Command("settings.open")),
    Binding::new(Global, Chord::key(KeyCode::F(2)), Command("settings.open")),
    Binding::new(Global, Chord::key(KeyCode::F(5)), Command("sync.now")),
    Binding::new(Settings, Chord::key(KeyCode::Esc), Command("settings.close")),
    Binding::new(Settings, Chord::key(KeyCode::Tab), Command("settings.next")),
    Binding::new(Settings, Chord::key(KeyCode::Down), Command("settings.next")),
    Binding::new(Settings, Chord::key(KeyCode::BackTab), Command("settings.previous")),
    Binding::new(Settings, Chord::key(KeyCode::Up), Command("settings.previous")),
    Binding::new(Settings, Chord::key(KeyCode::Enter), Command("settings.activate")),
    Binding::new(Settings, Chord::key(KeyCode::Backspace), Command("settings.erase")),
];
