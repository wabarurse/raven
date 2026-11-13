//! Keys of the note editor: CodeMirror's default commands as the desktop has them (E15–E18),
//! with Ctrl for ⌘. Formatting, links, find and the code-block keys join in phase 4.

use crossterm::event::KeyCode::{
    self, Backspace, Delete, Down, End, Enter, Home, Left, PageDown, PageUp, Right, Tab, Up,
};
use raven_core::editor::Action::{self, Move};
use raven_core::editor::Motion;

use super::Target::{Command, Edit};
use super::{Binding, Chord, Context::Editor, Legacy};

const fn key(code: KeyCode) -> Chord {
    Chord::key(code)
}

const fn go(chord: Chord, motion: Motion) -> Binding {
    Binding::new(Editor, chord, Edit(Move(motion, false)))
}

const fn select(chord: Chord, motion: Motion) -> Binding {
    Binding::new(Editor, chord.shift(), Edit(Move(motion, true)))
}

pub const BINDINGS: &[Binding] = &[
    // Motion, and the same keys with Shift to select.
    go(key(Left), Motion::Left),
    go(key(Right), Motion::Right),
    go(key(Up), Motion::Up),
    go(key(Down), Motion::Down),
    go(key(Left).alt(), Motion::WordLeft).desktop("⌥←"),
    go(key(Right).alt(), Motion::WordRight).desktop("⌥→"),
    go(key(Left).with_ctrl(), Motion::WordLeft),
    go(key(Right).with_ctrl(), Motion::WordRight),
    go(key(Home), Motion::LineStart),
    go(key(End), Motion::LineEnd),
    go(key(Home).with_ctrl(), Motion::DocStart).desktop("⌘↑"),
    go(key(End).with_ctrl(), Motion::DocEnd).desktop("⌘↓"),
    go(key(PageUp), Motion::PageUp),
    go(key(PageDown), Motion::PageDown),
    select(key(Left), Motion::Left),
    select(key(Right), Motion::Right),
    select(key(Up), Motion::Up),
    select(key(Down), Motion::Down),
    select(key(Left).alt(), Motion::WordLeft),
    select(key(Right).alt(), Motion::WordRight),
    select(key(Left).with_ctrl(), Motion::WordLeft),
    select(key(Right).with_ctrl(), Motion::WordRight),
    select(key(Home), Motion::LineStart),
    select(key(End), Motion::LineEnd),
    select(key(Home).with_ctrl(), Motion::DocStart),
    select(key(End).with_ctrl(), Motion::DocEnd),
    select(key(PageUp), Motion::PageUp),
    select(key(PageDown), Motion::PageDown),
    // Editing.
    Binding::new(Editor, key(Enter), Edit(Action::Newline)),
    // In a cell of a table ⇧↵ is a line break in the cell (E14); elsewhere it is ↵.
    // A legacy terminal sends ↵ for it: Alt-b is the break there.
    Binding::new(Editor, key(Enter).shift(), Edit(Action::SoftBreak))
        .legacy(Legacy::Chord(Chord::char('b').alt())),
    Binding::new(Editor, key(Backspace), Edit(Action::Backspace)),
    Binding::new(Editor, key(Backspace).shift(), Edit(Action::Backspace)),
    Binding::new(Editor, key(Delete), Edit(Action::Delete)),
    Binding::new(Editor, key(Backspace).alt(), Edit(Action::BackspaceWord)).desktop("⌥⌫"),
    Binding::new(Editor, key(Backspace).with_ctrl(), Edit(Action::BackspaceWord)),
    Binding::new(Editor, key(Delete).alt(), Edit(Action::DeleteWord)).desktop("⌥⌦"),
    Binding::new(Editor, key(Delete).with_ctrl(), Edit(Action::DeleteWord)),
    // Claimed in AGENTS.md: Tab / Shift-Tab nest lists, Mod-a selects the note.
    Binding::new(Editor, key(Tab), Edit(Action::Indent)).desktop("Tab"),
    Binding::new(Editor, key(KeyCode::BackTab), Edit(Action::Outdent)).desktop("⇧Tab"),
    Binding::new(Editor, Chord::ctrl('a'), Edit(Action::SelectAll)).desktop("⌘A"),
    // History and clipboard.
    Binding::new(Editor, Chord::ctrl('z'), Edit(Action::Undo)).desktop("⌘Z"),
    Binding::new(Editor, Chord::ctrl('y'), Edit(Action::Redo)).desktop("⌘⇧Z"),
    // A legacy terminal cannot tell this from Ctrl-Z; Ctrl-Y is the redo there.
    Binding::new(Editor, Chord::ctrl('z').shift(), Edit(Action::Redo))
        .legacy(Legacy::Unreachable)
        .desktop("⌘⇧Z"),
    Binding::new(Editor, Chord::ctrl('c'), Edit(Action::Copy)).desktop("⌘C"),
    Binding::new(Editor, Chord::ctrl('x'), Edit(Action::Cut)).desktop("⌘X"),
    Binding::new(Editor, Chord::ctrl('v'), Command("editor.paste")).desktop("⌘V"),
    // K3: the desktop follows a link on a click; the keyboard has Alt-Enter.
    Binding::new(Editor, key(Enter).alt(), Command("editor.follow-link")),
];
