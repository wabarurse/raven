//! The vim engine of the editor page (plan 2026-11-15-raven-tui-v2.md §1.3, phase V4): keys in,
//! the core's edit transactions out. Pure: no terminal, no IO, no clock.
//!
//! [`Vim::feed`] takes one key and a [`Buffer`]; the engine reads the buffer's rope, moves its
//! own cursor and hands the buffer [`Transaction`]s whose [`Group`] says where an undo step
//! begins, so `u` undoes exactly what vim's `u` undoes: one normal command, one insert session
//! (`i` … `Esc`), one `.`, one macro run, one `:s`. What the engine cannot do itself (write,
//! quit, follow a link, refine) comes back as an [`Effect`].
//!
//! The behaviour is held to the real vim by `golden/vim.mjs` (`golden/expected/vim.json`,
//! replayed in `golden.rs`); intentional differences are listed in [`DIFFERENCES`].

mod buffer;
mod doc;
mod engine;
pub mod ex;
mod insert;
mod key;
mod motion;
mod ops;
mod parse;
mod registers;
mod search;
mod textobj;
mod undo;

#[cfg(test)]
mod golden;
#[cfg(test)]
mod tests;

pub use buffer::{Buffer, Change, Edit, Group, MAX_STEPS, TextBuffer, Transaction, Undone};
pub use doc::Pos;
pub use engine::{Effect, ModeView, NoteState, Options, Vim};
pub use ex::ExCommand;
pub use key::{Key, parse_keys};
pub use parse::{AppKey, SHIFT_R_IS_REFINE};
pub use registers::{Clipboard, MemoryClipboard, RegKind, Register};

/// Where raven's engine does not do what vim does, on purpose. The golden checks each of these
/// cases against `ours` instead of vim's answer (`golden/cases/vim.json`, `differs`).
pub const DIFFERENCES: &[(&str, &str)] = &[
    (
        "R",
        "Shift+R is refine (plan D8, owner question 5); vim's Replace mode is on gR. One constant: parse::SHIFT_R_IS_REFINE.",
    ),
    ("gR", "is vim's R (Replace mode), not vim's virtual-replace gR; they differ only on tabs."),
    ("U", "line undo is not provided (plan §1.3): U does nothing."),
    ("Ctrl-Z", "undo in normal mode, as on the desktop; it never suspends (:suspend does)."),
    (
        "insert Ctrl-Z / Ctrl-Y",
        "undo / redo the insert run so far (desktop habit), not vim's Ctrl-Z / copy-from-above.",
    ),
    ("il al i* a* ic ac", "markdown text objects (link, emphasis, code span or fenced block); vim has none."),
    (
        "unnamed register",
        "is the system clipboard (clipboard=unnamedplus); text copied elsewhere is charwise unless it ends in a line break.",
    ),
    ("gj gk", "move by buffer line inside the engine; the editor page maps them to display rows (V5)."),
    (
        "regex",
        "vim patterns run on Rust's regex after translation: no \\zs \\ze, no back-references in patterns, \\< \\> are \\b.",
    ),
    (
        "recorded special keys",
        "a macro keeps arrows and Backspace as private-use chars, not vim's three-byte codes.",
    ),
];
