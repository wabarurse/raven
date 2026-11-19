//! Commands of phase 4 that remain: the view modes (W6; `:set raw` runs them). Find is vim's `/`.
//! The formatting commands themselves are edits (`keymap::Target::Edit`).

use raven_core::editor::Mode;

use super::CommandSpec;
use crate::screens::note;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "note.mode_live", title: "live preview", run: |app| note::set_mode(app, Mode::Live) },
    CommandSpec {
        id: "note.mode_source",
        title: "source mode",
        run: |app| note::set_mode(app, Mode::Source),
    },
    CommandSpec {
        id: "note.mode_reading",
        title: "reading view",
        run: |app| note::set_mode(app, Mode::Reading),
    },
];
