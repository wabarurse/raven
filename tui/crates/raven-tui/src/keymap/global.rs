//! Keys of the page shell (v2 V3): the popups over a page (`?`, `K`), the
//! command row while `:` or `/` is typed (the editor page's `:` is the vim engine's, V5).

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, PageDown, PageUp, Tab, Up};

use super::Context::{CommandRow, Popup};
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    // ⌥Space search went (owner 2026-11-16): `/` is the one search key, on every page.
    // Popups: the page's keys (`?`) and the peek (`K`).
    Binding::new(Popup, key(Up), Command("popup.up")),
    Binding::new(Popup, key(Down), Command("popup.down")),
    Binding::new(Popup, Chord::ctrl('p'), Command("popup.up")),
    Binding::new(Popup, Chord::ctrl('n'), Command("popup.down")),
    Binding::new(Popup, key(PageUp), Command("popup.page_up")),
    Binding::new(Popup, key(PageDown), Command("popup.page_down")),
    Binding::new(Popup, key(Enter), Command("popup.accept")),
    Binding::new(Popup, key(Esc), Command("popup.close")),
    // The command row.
    Binding::new(CommandRow, key(Enter), Command("row.accept")),
    Binding::new(CommandRow, key(Esc), Command("row.cancel")),
    Binding::new(CommandRow, Chord::ctrl('c'), Command("row.cancel")),
    Binding::new(CommandRow, key(Backspace), Command("row.erase")),
    Binding::new(CommandRow, key(Up), Command("row.older")),
    Binding::new(CommandRow, key(Down), Command("row.newer")),
    Binding::new(CommandRow, key(Tab), Command("row.complete")),
    Binding::new(CommandRow, Chord::ctrl('u'), Command("row.clear")),
    // Option+Delete (`ESC DEL`, `CSI 127;3u`) and vim's Ctrl-W: the word before the cursor.
    Binding::new(CommandRow, key(Backspace).alt(), Command("row.erase_word")),
    Binding::new(CommandRow, Chord::ctrl('w'), Command("row.erase_word")),
];
