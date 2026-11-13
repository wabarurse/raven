//! Keys of phase 4: formatting (E4), the task box (E5), leaving a code block (E10), find (E11)
//! and the view modes (W6) — the rows of the plan's key map (§4) that belong to the editor.

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, Up};
use raven_core::editor::Action::{ExitCodeBlock, Format, ToggleTask};
use raven_core::editor::Format::{Bold, Comment, Highlight, Italic, Link};

use super::Target::{Command, Edit};
use super::{Binding, Chord, Context::Editor, Context::Find, Context::Global, Legacy};

pub const BINDINGS: &[Binding] = &[
    // `formattingKeymap` of `editorExtensions.ts`.
    Binding::new(Editor, Chord::ctrl('b'), Edit(Format(Bold))).desktop("⌘B"),
    // A legacy terminal sends Ctrl-I as Tab, which nests lists.
    Binding::new(Editor, Chord::ctrl('i'), Edit(Format(Italic)))
        .legacy(Legacy::Chord(Chord::char('i').alt()))
        .desktop("⌘I"),
    Binding::new(Editor, Chord::ctrl('k'), Edit(Format(Link))).desktop("⌘K"),
    // … and Ctrl-Shift-H as Ctrl-H, which is what it sends for Ctrl-Backspace.
    Binding::new(Editor, Chord::ctrl('h').shift(), Edit(Format(Highlight)))
        .legacy(Legacy::Chord(Chord::char('h').alt()))
        .desktop("⌘⇧H"),
    Binding::new(Editor, Chord::ctrl('/'), Edit(Format(Comment))).desktop("⌘/"),
    // Claimed in AGENTS.md: Mod-l is the task box.
    Binding::new(Editor, Chord::ctrl('l'), Edit(ToggleTask)).desktop("⌘L"),
    // Esc always leaves a code block; Ctrl-Enter is Enter to a legacy terminal.
    Binding::new(Editor, Chord::key(Esc), Edit(ExitCodeBlock)).desktop("Esc"),
    Binding::new(Editor, Chord::key(Enter).with_ctrl(), Edit(ExitCodeBlock))
        .legacy(Legacy::Unreachable)
        .desktop("⌘Enter"),
    Binding::new(Editor, Chord::ctrl('f'), Command("editor.find")).desktop("⌘F"),
    // The desktop keeps these two in the note menu (phase 5); a terminal needs a key until then.
    Binding::new(Editor, Chord::char('e').alt(), Command("note.cycle_mode")),
    Binding::new(Editor, Chord::char('t').alt(), Command("editor.toggle_toolbar")),
    Binding::new(Global, Chord::ctrl('e'), Command("note.toggle_reading")).desktop("⌘E"),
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
    Binding::new(Find, Chord::ctrl('f'), Command("editor.find")).desktop("⌘F"),
];
