//! Keys of phase 10: ✦ refine (R1, R2) and "export pdf…" (P2): the refine bar and the path
//! prompt. Starting them is the editor's (`R`, `:refine`, `:export`, v2 V5).

use crossterm::event::KeyCode::{Backspace, Enter, Esc};

use super::Context::{Prompt, Refine};
use super::Target::Command;
use super::{Binding, Chord};

pub const BINDINGS: &[Binding] = &[
    // Refine is Shift+R in Normal and Visual mode (the engine's `R`, v2 §1.3), `:refine`, and
    // `u` undoes it (one undo step); export is `:export`. While the note has a refine bar
    // (`RefineStatus.svelte`), Esc in Normal mode cancels a running refine as on the desktop
    // and closes the bar a click closes there.
    Binding::new(Refine, Chord::key(Esc), Command("refine.dismiss")).desktop("Esc"),
    // The path prompt that stands in for the save dialog.
    Binding::new(Prompt, Chord::key(Enter), Command("export.confirm")),
    Binding::new(Prompt, Chord::key(Esc), Command("export.cancel")),
    Binding::new(Prompt, Chord::key(Backspace), Command("export.erase")),
];
