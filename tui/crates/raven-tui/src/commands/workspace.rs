//! Commands of the workspace shell (phase 5): the ribbon's views, tabs and history, the split
//! pane, the popups and the pane borders.

use raven_core::workspace::Direction;

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens::{self, NOTE};
use crate::shell::{self, MenuKind, Popup, View, help, overlay, palette};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "view.notes", title: "notes", run: |app| shell::set_view(app, View::Notes) },
    CommandSpec {
        id: "view.handwritten",
        title: "handwritten",
        run: |app| shell::set_view(app, View::Hnotes),
    },
    CommandSpec { id: "view.graph", title: "graph", run: |app| shell::set_view(app, View::Graph) },
    CommandSpec { id: "spotlight.toggle", title: "spotlight", run: palette::toggle_spotlight },
    CommandSpec { id: "switcher.open", title: "quick switcher", run: palette::open_switcher },
    CommandSpec { id: "tab.close", title: "close tab", run: close_tab },
    CommandSpec { id: "tab.next", title: "next tab", run: |app| shell::cycle(app, 1) },
    CommandSpec { id: "tab.previous", title: "previous tab", run: |app| shell::cycle(app, -1) },
    CommandSpec { id: "tab.move_left", title: "move tab left", run: |app| move_tab(app, -1) },
    CommandSpec { id: "tab.move_right", title: "move tab right", run: |app| move_tab(app, 1) },
    CommandSpec {
        id: "history.back",
        title: "navigate back",
        run: |app| shell::travel(app, Direction::Back),
    },
    CommandSpec {
        id: "history.forward",
        title: "navigate forward",
        run: |app| shell::travel(app, Direction::Forward),
    },
    CommandSpec { id: "split.toggle", title: "split right", run: shell::toggle_split },
    CommandSpec { id: "split.close", title: "close split", run: |app| shell::set_split(app, None, None) },
    CommandSpec { id: "note.menu", title: "note options", run: note_menu },
    CommandSpec { id: "help.open", title: "keys", run: toggle_help },
    CommandSpec { id: "border.left", title: "move the pane border left", run: |app| shell::resize(app, -1) },
    CommandSpec { id: "border.right", title: "move the pane border right", run: |app| shell::resize(app, 1) },
    CommandSpec { id: "popup.up", title: "previous item", run: |app| overlay::step(app, -1) },
    CommandSpec { id: "popup.down", title: "next item", run: |app| overlay::step(app, 1) },
    CommandSpec { id: "popup.page_up", title: "a page up", run: |app| overlay::step(app, -8) },
    CommandSpec { id: "popup.page_down", title: "a page down", run: |app| overlay::step(app, 8) },
    CommandSpec { id: "popup.accept", title: "open or choose", run: |app| overlay::accept(app, false) },
    CommandSpec {
        id: "popup.create",
        title: "create a note with this title",
        run: |app| overlay::accept(app, true),
    },
    CommandSpec { id: "popup.close", title: "close", run: close_popup },
    CommandSpec { id: "popup.erase", title: "erase", run: overlay::erase },
];

/// ⌘W: the active tab closes, saved first.
fn close_tab(app: &mut App) -> Vec<Command> {
    match app.shell.workspace.active.clone().filter(|id| !id.is_empty()) {
        Some(id) => shell::close_tab(app, &id),
        None => Vec::new(),
    }
}

fn move_tab(app: &mut App, by: isize) -> Vec<Command> {
    match app.shell.workspace.active.clone() {
        Some(id) => shell::move_tab(app, &id, by),
        None => Vec::new(),
    }
}

/// The options of the note that has the keyboard, under the button that opens them.
fn note_menu(app: &mut App) -> Vec<Command> {
    let layout = app.layout();
    if app.note.is_none() {
        // A handwritten note in the main pane has its own options (preview, open externally).
        if crate::hnotes::pane::is_drawn(app) && crate::hnotes::shown_id(app).is_some() {
            let at = layout.tabs.map_or((layout.note.x, layout.note.y), |strip| {
                (strip.right().saturating_sub(24), strip.y + 1)
            });
            app.set_focus(screens::HNOTE);
            shell::menu::open(app, MenuKind::Hnote, at);
        }
        return Vec::new();
    }
    let at = match (app.shell.in_split, layout.split_bar, layout.tabs) {
        (true, Some(bar), _) => (bar.right().saturating_sub(24), bar.y + 1),
        (_, _, Some(strip)) => (strip.right().saturating_sub(24), strip.y + 1),
        _ => (layout.note.x, layout.note.y),
    };
    if app.focus != NOTE && app.focus != screens::FIND {
        app.set_focus(NOTE);
    }
    shell::menu::open(app, MenuKind::Note, at);
    Vec::new()
}

fn toggle_help(app: &mut App) -> Vec<Command> {
    if matches!(app.shell.popup, Some(Popup::Help { .. })) {
        shell::close_popup(app);
    } else {
        shell::open_popup(app, Popup::Help { scroll: 0 });
        help::scroll(app, 0);
    }
    Vec::new()
}

fn close_popup(app: &mut App) -> Vec<Command> {
    shell::close_popup(app);
    Vec::new()
}
