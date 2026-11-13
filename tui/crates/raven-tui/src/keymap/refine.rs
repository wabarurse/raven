//! Keys of phase 10: ✦ refine (R1, R2) and "export pdf…" (P2). On the desktop both are buttons
//! and menu items without a shortcut; a terminal needs keys. The note menu (Alt-m) lists both
//! too.

use crossterm::event::KeyCode::{Backspace, Enter, Esc};

use super::Context::{Editor, Prompt, Refine};
use super::Target::Command;
use super::{Binding, Chord};

pub const BINDINGS: &[Binding] = &[
    // The desktop's ✦ button: refine the note or the highlighted lines; on a running refine it
    // cancels, on a finished one it refines again.
    Binding::new(Editor, Chord::char('r').alt(), Command("note.refine")),
    Binding::new(Editor, Chord::char('p').alt(), Command("note.export_pdf")),
    // While the note with the keyboard has a refine bar (`RefineStatus.svelte`): Esc cancels a
    // running refine as on the desktop, and closes the bar a click closes there.
    Binding::new(Refine, Chord::key(Esc), Command("refine.dismiss")).desktop("Esc"),
    Binding::new(Refine, Chord::char('u').alt(), Command("refine.revert")),
    // The path prompt that stands in for the save dialog.
    Binding::new(Prompt, Chord::key(Enter), Command("export.confirm")),
    Binding::new(Prompt, Chord::key(Esc), Command("export.cancel")),
    Binding::new(Prompt, Chord::key(Backspace), Command("export.erase")),
];
