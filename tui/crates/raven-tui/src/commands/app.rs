//! Commands of the app shell.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "app.quit", title: "quit", run: quit },
    CommandSpec { id: "app.focus_next", title: "focus the next pane", run: focus_next },
];

/// Saves what is unsaved, then leaves (W12: autosave also flushes on quit).
fn quit(app: &mut App) -> Vec<Command> {
    app.quit()
}

fn focus_next(app: &mut App) -> Vec<Command> {
    let next = if app.focus == screens::EXPLORER { screens::NOTE } else { screens::EXPLORER };
    app.set_focus(next);
    Vec::new()
}
