//! Commands of the share settings (P1; the popup since 2026-11-16): `S` opens it.

use super::CommandSpec;
use crate::share;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec {
        id: "note.share",
        title: "share settings: public / private, open in browser, export pdf",
        run: share::open_menu,
    },
    CommandSpec { id: "note.toggle_public", title: "public link", run: share::toggle_public },
    CommandSpec { id: "note.open_in_browser", title: "open in browser", run: share::open_in_browser },
    CommandSpec { id: "note.copy_link", title: "copy link", run: share::copy_link },
];
