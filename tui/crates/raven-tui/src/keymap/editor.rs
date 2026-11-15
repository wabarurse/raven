//! Keys of the editor page (v2 §1.3, phase V5). The editor is vim: almost every key goes to the
//! engine (`raven_core::vim`, through `vim_editor`), which parses commands itself. The rows here
//! are the keys the page answers before the engine sees them — the desktop's formatting chords
//! in Insert and Visual mode (`formattingKeymap` of `editorExtensions.ts`; the Alt fallbacks
//! where a legacy terminal cannot send the chord, §1.6), the task box, and redo on
//! Ctrl-Shift-Z where the kitty keyboard protocol can send it.

use raven_core::editor::Action::{Format, ToggleTask};
use raven_core::editor::Format::{Bold, Comment, Highlight, Italic, Link};

use super::Target::{Command, Edit};
use super::{Binding, Chord, Context::Editor, Legacy, Mode};

const fn ins(chord: Chord, target: super::Target) -> Binding {
    Binding::new(Editor, chord, target).mode(Mode::Insert)
}

const fn vis(chord: Chord, target: super::Target) -> Binding {
    Binding::new(Editor, chord, target).mode(Mode::Visual)
}

pub const BINDINGS: &[Binding] = &[
    // Insert mode: the desktop's chords.
    ins(Chord::ctrl('b'), Edit(Format(Bold))).desktop("⌘B"),
    // A legacy terminal sends Ctrl-I as Tab, which nests lists.
    ins(Chord::ctrl('i'), Edit(Format(Italic))).legacy(Legacy::Chord(Chord::char('i').alt())).desktop("⌘I"),
    ins(Chord::ctrl('k'), Edit(Format(Link))).desktop("⌘K"),
    // … and Ctrl-Shift-H as Ctrl-H, which is Backspace there.
    ins(Chord::ctrl('h').shift(), Edit(Format(Highlight)))
        .legacy(Legacy::Chord(Chord::char('h').alt()))
        .desktop("⌘⇧H"),
    ins(Chord::ctrl('/'), Edit(Format(Comment))).desktop("⌘/"),
    // Claimed in AGENTS.md: Mod-l is the task box (Normal mode: the engine's Ctrl-L).
    ins(Chord::ctrl('l'), Edit(ToggleTask)).desktop("⌘L"),
    // Ctrl-Z undoes the insert run (the engine's); redo is Ctrl-Y there, and Ctrl-Shift-Z where
    // the kitty protocol tells it from Ctrl-Z.
    ins(Chord::ctrl('y'), Command("editor.redo")).desktop("⌘⇧Z"),
    ins(Chord::ctrl('z').shift(), Command("editor.redo")).legacy(Legacy::Unreachable).desktop("⌘⇧Z"),
    // Visual mode: the same chords wrap the selection.
    vis(Chord::ctrl('b'), Edit(Format(Bold))).desktop("⌘B"),
    vis(Chord::ctrl('i'), Edit(Format(Italic))).legacy(Legacy::Chord(Chord::char('i').alt())).desktop("⌘I"),
    vis(Chord::ctrl('k'), Edit(Format(Link))).desktop("⌘K"),
    vis(Chord::ctrl('h').shift(), Edit(Format(Highlight)))
        .legacy(Legacy::Chord(Chord::char('h').alt()))
        .desktop("⌘⇧H"),
    vis(Chord::ctrl('/'), Edit(Format(Comment))).desktop("⌘/"),
    // … and the task box on every line of the selection.
    vis(Chord::ctrl('l'), Edit(ToggleTask)).desktop("⌘L"),
    // Normal mode: Ctrl-R redoes (vim); Ctrl-Shift-Z too where it can be sent.
    Binding::normal(Editor, Chord::ctrl('r'), Command("editor.redo")),
    Binding::normal(Editor, Chord::ctrl('z').shift(), Command("editor.redo"))
        .legacy(Legacy::Unreachable)
        .desktop("⌘⇧Z"),
];
