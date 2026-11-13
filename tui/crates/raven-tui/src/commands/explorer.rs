//! Commands of the note list.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "explorer.toggle", title: "toggle the explorer", run: toggle },
    CommandSpec { id: "explorer.up", title: "previous note", run: |app| step(app, -1) },
    CommandSpec { id: "explorer.down", title: "next note", run: |app| step(app, 1) },
    CommandSpec { id: "explorer.page_up", title: "a page up in the list", run: |app| page(app, -1) },
    CommandSpec { id: "explorer.page_down", title: "a page down in the list", run: |app| page(app, 1) },
    CommandSpec { id: "explorer.first", title: "first note", run: |app| step(app, isize::MIN) },
    CommandSpec { id: "explorer.last", title: "last note", run: |app| step(app, isize::MAX) },
    CommandSpec { id: "explorer.open", title: "open the selected note", run: open },
];

fn toggle(app: &mut App) -> Vec<Command> {
    app.explorer.hidden = !app.explorer.hidden;
    app.set_focus(if app.explorer.hidden { screens::NOTE } else { screens::EXPLORER });
    Vec::new()
}

fn step(app: &mut App, by: isize) -> Vec<Command> {
    let count = app.list_len();
    app.explorer.step(by, count);
    Vec::new()
}

fn page(app: &mut App, direction: isize) -> Vec<Command> {
    let rows = app.layout().explorer_rows().max(1) as isize;
    step(app, direction * (rows - 1).max(1))
}

fn open(app: &mut App) -> Vec<Command> {
    let Some(id) = app.listed(app.explorer.selected).map(|note| note.id.clone()) else {
        return Vec::new();
    };
    app.open_note(&id)
}
