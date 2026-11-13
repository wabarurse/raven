//! Commands of phase 4: the view modes (W6), the formatting toolbar (W8) and find in note (E11).
//! The formatting commands themselves are edits (`keymap::Target::Edit`).

use raven_core::editor::Mode;

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens::{find_bar, note};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "note.toggle_reading", title: "toggle reading view", run: toggle_reading },
    CommandSpec { id: "note.cycle_mode", title: "next view mode", run: cycle_mode },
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
    CommandSpec { id: "editor.toggle_toolbar", title: "formatting toolbar", run: toggle_toolbar },
    CommandSpec { id: "editor.find", title: "find in note", run: find_bar::open },
    CommandSpec { id: "find.next", title: "next match", run: |app| find_bar::step(app, true) },
    CommandSpec { id: "find.previous", title: "previous match", run: |app| find_bar::step(app, false) },
    CommandSpec { id: "find.close", title: "close find", run: find_bar::close },
    CommandSpec { id: "find.erase", title: "erase in find", run: find_bar::erase },
    CommandSpec { id: "find.select_all", title: "select the find text", run: select_find_text },
];

fn mode(app: &App) -> Option<Mode> {
    app.note.as_ref().map(|open| open.editor.mode())
}

/// ⌘E on the desktop: reading view, and back to live preview from it.
fn toggle_reading(app: &mut App) -> Vec<Command> {
    match mode(app) {
        Some(Mode::Reading) => note::set_mode(app, Mode::Live),
        Some(_) => note::set_mode(app, Mode::Reading),
        None => Vec::new(),
    }
}

/// The desktop's three-way switch sits in the note menu (phase 5); until then one key walks it.
fn cycle_mode(app: &mut App) -> Vec<Command> {
    match mode(app) {
        Some(Mode::Live) => note::set_mode(app, Mode::Source),
        Some(Mode::Source) => note::set_mode(app, Mode::Reading),
        Some(Mode::Reading) => note::set_mode(app, Mode::Live),
        None => Vec::new(),
    }
}

fn toggle_toolbar(app: &mut App) -> Vec<Command> {
    app.toolbar = !app.toolbar;
    app.sync_viewport();
    Vec::new()
}

/// Mod-a in the find field selects its text, not the note (E9's scope rule).
fn select_find_text(app: &mut App) -> Vec<Command> {
    if let Some(open) = app.note.as_mut() {
        open.find_selected = open.editor.find_query().is_some_and(|query| !query.is_empty());
    }
    Vec::new()
}
