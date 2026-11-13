//! Commands of the editor that are more than an edit (edits are `keymap::Target::Edit`).

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "editor.paste", title: "paste", run: paste },
    CommandSpec {
        id: "editor.follow-link",
        title: "follow link",
        run: crate::screens::note::follow_at_caret,
    },
];

/// Ctrl-V asks for the system clipboard; the text comes back as an event. (A paste made with
/// the terminal's own shortcut arrives as a bracketed paste instead.)
fn paste(app: &mut App) -> Vec<Command> {
    if app.note.is_some() { vec![Command::ReadClipboard] } else { Vec::new() }
}
