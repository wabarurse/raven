//! Commands of phase 9's public link (P1): the ids the note menu lists.

use super::CommandSpec;
use crate::share;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "note.toggle_public", title: "public link", run: share::toggle_public },
    CommandSpec { id: "note.open_in_browser", title: "open in browser", run: share::open_in_browser },
    CommandSpec { id: "note.copy_link", title: "copy link", run: share::copy_link },
];
