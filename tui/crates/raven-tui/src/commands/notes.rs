//! Commands on notes.

use super::CommandSpec;
use crate::app::App;
use crate::event::{Command, StoreRequest};

pub const COMMANDS: &[CommandSpec] = &[CommandSpec { id: "note.new", title: "new note", run: new_note }];

/// X6: a note titled `new note (N)`, opened as soon as the store has made it.
fn new_note(app: &mut App) -> Vec<Command> {
    let mut commands = app.flush_draft();
    commands.push(Command::Store(StoreRequest::Create));
    commands
}
