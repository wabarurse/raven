//! Commands of the page shell (v2 V3): back, ⌥Space search, the page's keys, the popups and the
//! command row.

use raven_core::editor::Action;

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::shell::row::{self, Kind};
use crate::shell::{self, Popup, help, overlay, palette};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "page.back", title: "back", run: shell::back },
    CommandSpec { id: "search.open", title: "search notes and hnotes", run: palette::toggle_spotlight },
    CommandSpec { id: "help.open", title: "keys of this page", run: toggle_help },
    CommandSpec { id: "editor.escape", title: "leave a code block, else back to the list", run: escape },
    CommandSpec { id: "popup.up", title: "previous item", run: |app| overlay::step(app, -1) },
    CommandSpec { id: "popup.down", title: "next item", run: |app| overlay::step(app, 1) },
    CommandSpec { id: "popup.page_up", title: "a page up", run: |app| overlay::step(app, -8) },
    CommandSpec { id: "popup.page_down", title: "a page down", run: |app| overlay::step(app, 8) },
    CommandSpec { id: "popup.accept", title: "open", run: overlay::accept },
    CommandSpec { id: "popup.close", title: "close", run: close_popup },
    CommandSpec { id: "popup.erase", title: "erase", run: overlay::erase },
    CommandSpec { id: "row.command", title: "command row (:)", run: |app| row::open(app, Kind::Command) },
    CommandSpec { id: "row.search", title: "search this list (/)", run: |app| row::open(app, Kind::Search) },
    CommandSpec { id: "row.accept", title: "run / keep the search", run: row::accept },
    CommandSpec { id: "row.cancel", title: "cancel", run: row::cancel },
    CommandSpec { id: "row.erase", title: "erase", run: row::erase },
    CommandSpec { id: "row.clear", title: "erase the line", run: row::clear },
    CommandSpec { id: "row.older", title: "earlier command", run: |app| row::browse(app, true) },
    CommandSpec { id: "row.newer", title: "later command", run: |app| row::browse(app, false) },
    CommandSpec { id: "row.complete", title: "complete the command", run: row::complete },
];

fn toggle_help(app: &mut App) -> Vec<Command> {
    if matches!(app.shell.popup, Some(Popup::Help { .. })) {
        shell::close_popup(app);
    } else {
        let page = shell::top(app).screen();
        shell::open_popup(app, Popup::Help { scroll: 0, page });
        help::scroll(app, 0);
    }
    Vec::new()
}

fn close_popup(app: &mut App) -> Vec<Command> {
    shell::close_popup(app);
    Vec::new()
}

/// Esc in the (modeless, until V5) editor: out of a code block first, as on the desktop;
/// anywhere else back to the page the editor was opened from.
fn escape(app: &mut App) -> Vec<Command> {
    let Some(open) = app.note.as_ref() else { return shell::back(app) };
    let before = (open.editor.revision(), open.editor.selection());
    let commands = app.edit(Action::ExitCodeBlock);
    let after = app.note.as_ref().map(|open| (open.editor.revision(), open.editor.selection()));
    if after == Some(before) {
        let mut commands = commands;
        commands.extend(shell::back(app));
        return commands;
    }
    commands
}
