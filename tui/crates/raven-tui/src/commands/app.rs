//! Commands of the app shell.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens;
use crate::shell;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "app.quit", title: "quit", run: quit },
    CommandSpec { id: "app.focus_next", title: "focus the next pane", run: focus_next },
];

/// Saves what is unsaved, then leaves (W12: autosave also flushes on quit).
fn quit(app: &mut App) -> Vec<Command> {
    app.quit()
}

fn focus_next(app: &mut App) -> Vec<Command> {
    // The graph tab has its own round (phase 7).
    if let Some(commands) = crate::graph::focus_next(app) {
        return commands;
    }
    // So has a handwritten note (phase 9).
    if let Some(commands) = crate::hnotes::focus_next(app) {
        return commands;
    }
    // The explorer, the note, the split pane's note, and round again.
    let has_split = app.shell.split.is_some() && app.layout().other.is_some();
    if app.focus == screens::EXPLORER || app.layout().explorer.is_none() && (app.shell.in_split || !has_split)
    {
        let commands = shell::focus_pane(app, false);
        app.set_focus(screens::NOTE);
        return commands;
    }
    if !app.shell.in_split && has_split {
        let commands = shell::focus_pane(app, true);
        app.set_focus(screens::NOTE);
        return commands;
    }
    app.set_focus(screens::EXPLORER);
    Vec::new()
}
