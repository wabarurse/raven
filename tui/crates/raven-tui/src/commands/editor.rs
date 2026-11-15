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
    CommandSpec { id: "editor.redo", title: "redo", run: redo },
];

/// Ctrl-V asks for the system clipboard; the text comes back as an event. (A paste made with
/// the terminal's own shortcut arrives as a bracketed paste instead.)
fn paste(app: &mut App) -> Vec<Command> {
    if app.note.is_some() {
        app.vim.paste_wanted = true;
        vec![Command::ReadClipboard]
    } else {
        Vec::new()
    }
}

/// Redo: vim's Ctrl-R in Normal mode, Ctrl-Y in Insert mode (the insert run), for the rows a
/// kitty-protocol terminal reaches with Ctrl-Shift-Z.
fn redo(app: &mut App) -> Vec<Command> {
    use raven_core::vim::{Key, ModeView};
    let key = match crate::vim_editor::mode(app) {
        ModeView::Insert | ModeView::Replace => Key::Ctrl('y'),
        _ => Key::Ctrl('r'),
    };
    crate::vim_editor::feed_key(app, key)
}
