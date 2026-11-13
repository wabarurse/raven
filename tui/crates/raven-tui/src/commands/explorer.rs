//! Commands of the note list.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens;
use crate::screens::explorer::{self, Section};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "explorer.toggle", title: "toggle the explorer", run: toggle },
    CommandSpec { id: "explorer.up", title: "previous note", run: |app| step(app, -1) },
    CommandSpec { id: "explorer.down", title: "next note", run: |app| step(app, 1) },
    CommandSpec { id: "explorer.page_up", title: "a page up in the list", run: |app| page(app, -1) },
    CommandSpec { id: "explorer.page_down", title: "a page down in the list", run: |app| page(app, 1) },
    CommandSpec { id: "explorer.first", title: "first note", run: |app| step(app, isize::MIN) },
    CommandSpec { id: "explorer.last", title: "last note", run: |app| step(app, isize::MAX) },
    CommandSpec { id: "explorer.open", title: "open the selected note", run: explorer::activate },
    CommandSpec { id: "explorer.next_section", title: "next section", run: |app| section(app, 1) },
    CommandSpec { id: "explorer.previous_section", title: "previous section", run: |app| section(app, -1) },
    CommandSpec { id: "explorer.sort", title: "change sort order", run: sort_menu },
    CommandSpec { id: "explorer.menu", title: "actions for the selected note", run: row_menu },
];

/// X2: notes, bookmarks, trash, around the ends.
fn section(app: &mut App, by: isize) -> Vec<Command> {
    let all = Section::ALL;
    let at = all.iter().position(|section| *section == app.explorer.section).unwrap_or(0) as isize;
    explorer::set_section(app, all[(at + by).rem_euclid(all.len() as isize) as usize]);
    Vec::new()
}

fn sort_menu(app: &mut App) -> Vec<Command> {
    explorer::open_sort_menu(app);
    Vec::new()
}

fn row_menu(app: &mut App) -> Vec<Command> {
    explorer::open_row_menu(app, None);
    Vec::new()
}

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
