//! Keys of the page shell (v2 V3): ⌥Space search on every page, the popups over a page, the
//! command row while `:` or `/` is typed, and the editor page's way out until V5 makes it modal.

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, PageDown, PageUp, Tab, Up};

use super::Context::{CommandRow, Editor, Global, Popup};
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    // ⌥Space (v2 §1.6): ESC SP with Option as Meta (and from every kitty-protocol terminal) …
    Binding::new(Global, Chord::char(' ').alt(), Command("search.open")).desktop("⌥Space"),
    // … and U+00A0, what Apple Terminal sends with "Use Option as Meta key" off.
    Binding::new(Global, Chord::char('\u{a0}'), Command("search.open")),
    // The editor is modeless until V5: Esc (outside a code block) goes back to the list, Alt-X
    // opens the command row there.
    Binding::new(Editor, key(Esc), Command("editor.escape")).desktop("Esc"),
    Binding::new(Editor, Chord::char('x').alt(), Command("row.command")),
    // Popups: the search (S4) and the page's keys.
    Binding::new(Popup, key(Up), Command("popup.up")),
    Binding::new(Popup, key(Down), Command("popup.down")),
    Binding::new(Popup, Chord::ctrl('p'), Command("popup.up")),
    Binding::new(Popup, Chord::ctrl('n'), Command("popup.down")),
    Binding::new(Popup, key(PageUp), Command("popup.page_up")),
    Binding::new(Popup, key(PageDown), Command("popup.page_down")),
    Binding::new(Popup, key(Enter), Command("popup.accept")),
    Binding::new(Popup, key(Esc), Command("popup.close")),
    Binding::new(Popup, key(Backspace), Command("popup.erase")),
    // The command row.
    Binding::new(CommandRow, key(Enter), Command("row.accept")),
    Binding::new(CommandRow, key(Esc), Command("row.cancel")),
    Binding::new(CommandRow, Chord::ctrl('c'), Command("row.cancel")),
    Binding::new(CommandRow, key(Backspace), Command("row.erase")),
    Binding::new(CommandRow, key(Up), Command("row.older")),
    Binding::new(CommandRow, key(Down), Command("row.newer")),
    Binding::new(CommandRow, key(Tab), Command("row.complete")),
    Binding::new(CommandRow, Chord::ctrl('u'), Command("row.clear")),
];
