//! Keys of the workspace shell (phase 5): views, tabs, history, the popups, the pane borders.
//! Plan §1 rows S2, S4, S9, S13, W1–W4, W11, X10.

use crossterm::event::KeyCode::{
    self, BackTab, Backspace, Down, Enter, Esc, Left, PageDown, PageUp, Right, Tab, Up,
};

use super::Context::{Explorer, Global, Popup};
use super::Target::Command;
use super::{Binding, Chord, Legacy};

const fn key(code: KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    // S2: the ribbon's four views.
    Binding::new(Global, Chord::char('1').alt(), Command("view.notes")),
    Binding::new(Global, Chord::char('2').alt(), Command("view.handwritten")),
    Binding::new(Global, Chord::char('3').alt(), Command("view.graph")),
    Binding::new(Global, Chord::char('4').alt(), Command("settings.open")),
    // S4: inside the editor Ctrl-K stays "link", as ⌘K does on the desktop.
    Binding::new(Global, Chord::ctrl('k'), Command("spotlight.toggle")).desktop("⌘K"),
    Binding::new(Global, Chord::char(' ').alt(), Command("spotlight.toggle")).desktop("⌥Space"),
    Binding::new(Global, Chord::ctrl('o'), Command("switcher.open")).desktop("⌘O"),
    Binding::new(Global, Chord::ctrl('w'), Command("tab.close")).desktop("⌘W"),
    // W2: a legacy terminal sends Ctrl-Tab as Tab.
    Binding::new(Global, key(Tab).with_ctrl(), Command("tab.next"))
        .legacy(Legacy::Chord(Chord::char('.').alt()))
        .desktop("⌃Tab"),
    Binding::new(Global, key(BackTab).with_ctrl(), Command("tab.previous"))
        .legacy(Legacy::Chord(Chord::char(',').alt()))
        .desktop("⌃⇧Tab"),
    // W4: the keyboard's tab drag.
    Binding::new(Global, key(PageUp).with_ctrl().shift(), Command("tab.move_left")),
    Binding::new(Global, key(PageDown).with_ctrl().shift(), Command("tab.move_right")),
    // W3: the desktop has buttons only. Inside the editor Alt-←/→ move by a word.
    Binding::new(Global, key(Left).alt(), Command("history.back")),
    Binding::new(Global, key(Right).alt(), Command("history.forward")),
    // X10: a legacy terminal sends Ctrl-J as Enter; Ctrl-\ is the key there.
    Binding::new(Global, Chord::ctrl('j'), Command("explorer.toggle"))
        .legacy(Legacy::Unreachable)
        .desktop("⌘J"),
    Binding::new(Global, Chord::char('m').alt(), Command("note.menu")),
    // S13: the desktop's tooltips.
    Binding::new(Global, key(KeyCode::F(1)), Command("help.open")),
    // S9: the border of the pane that has the keyboard. Inside the editor Ctrl-Shift-←/→
    // select by a word, so the border has a second chord.
    Binding::new(Global, key(Left).with_ctrl().shift(), Command("border.left")),
    Binding::new(Global, key(Right).with_ctrl().shift(), Command("border.right")),
    Binding::new(Global, key(Left).with_ctrl().alt(), Command("border.left")),
    Binding::new(Global, key(Right).with_ctrl().alt(), Command("border.right")),
    // The explorer's sections, sort menu and row menu.
    Binding::new(Explorer, key(Tab), Command("explorer.next_section")),
    Binding::new(Explorer, key(BackTab), Command("explorer.previous_section")),
    Binding::new(Explorer, Chord::char('s'), Command("explorer.sort")),
    Binding::new(Explorer, Chord::char('m'), Command("explorer.menu")),
    Binding::new(Explorer, Chord::char('?'), Command("help.open")),
    // Popups: the quick switcher, the spotlight, menus, the key overlay.
    Binding::new(Popup, key(Up), Command("popup.up")),
    Binding::new(Popup, key(Down), Command("popup.down")),
    Binding::new(Popup, key(PageUp), Command("popup.page_up")),
    Binding::new(Popup, key(PageDown), Command("popup.page_down")),
    Binding::new(Popup, key(Enter), Command("popup.accept")),
    // W11: Shift-Enter always creates. A legacy terminal cannot tell it from Enter.
    Binding::new(Popup, key(Enter).shift(), Command("popup.create"))
        .legacy(Legacy::Chord(key(Enter).alt()))
        .desktop("⇧↵"),
    Binding::new(Popup, key(Esc), Command("popup.close")),
    Binding::new(Popup, key(Backspace), Command("popup.erase")),
];
