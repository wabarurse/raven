//! Commands of the app shell.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;

pub const COMMANDS: &[CommandSpec] = &[CommandSpec { id: "app.quit", title: "quit", run: quit }];

/// Saves what is unsaved, then leaves (W12: autosave also flushes on quit).
fn quit(app: &mut App) -> Vec<Command> {
    app.quit()
}
