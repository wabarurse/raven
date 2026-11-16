//! The note open in the editor is this app's alone (owner 2026-11-16: "if a terminal is already
//! editing note x, we only lock that note saying its already opened somewhere").
//!
//! Showing a note takes `locks/note-<id>` (`raven_store::locks`); leaving it, quitting or dying
//! drops it. A note another raven-tui holds opens read-only: [`READ_ONLY`] on the status row,
//! nothing typed, pasted, refined, renamed, published or trashed reaches the store (any change
//! to the text is put back, and the store requests about it are dropped), and the view follows
//! the other app's saves (the store thread notices them, `store_worker`). Every second the lock
//! is tried again; once the other app lets go the note is editable here, said once.
//!
//! Without [`init`] (the flows tests, `--self-test`) nothing is locked and every note is
//! editable.

use std::path::PathBuf;
use std::sync::OnceLock;

use raven_store::locks::{self, FileLock};

use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::shell::toast;

/// On the status row while the note is held elsewhere.
pub const READ_ONLY: &str = "note open in another raven-tui (read-only)";
/// Said when the other app let go.
pub const EDITABLE: &str = "the other raven-tui closed this note: you can edit it now";
/// Said when a change to a note held elsewhere was refused.
pub const REFUSED: &str = "this note is open in another raven-tui (read-only here)";
/// How often a held note is tried again.
pub const RETRY_MS: u64 = 1000;

static LOCKS_DIR: OnceLock<PathBuf> = OnceLock::new();

/// Turns note locking on, with the lock files under `dir` (`~/.raven/locks`).
pub fn init(dir: PathBuf) {
    let _ = LOCKS_DIR.set(dir);
}

fn dir() -> Option<&'static PathBuf> {
    LOCKS_DIR.get()
}

/// What this app knows of the lock of the open note.
#[derive(Debug, Default)]
pub struct State {
    /// The lock this app holds, and for which note.
    held: Option<(String, FileLock)>,
    /// The open note is held by another app: read-only here.
    pub read_only: Option<String>,
    /// When the lock is next tried again.
    retry_at: u64,
}

/// Whether the open note is read-only here.
pub fn read_only(app: &App) -> bool {
    app.note.as_ref().is_some_and(|open| app.note_lock.read_only.as_deref() == Some(open.id.as_str()))
}

/// Whether another app holds note `id` (never for a note this app holds itself).
pub fn held_elsewhere(app: &App, id: &str) -> bool {
    let Some(dir) = dir() else { return false };
    if app.note_lock.held.as_ref().is_some_and(|(held, _)| held == id) {
        return false;
    }
    if app.note_lock.read_only.as_deref() == Some(id) {
        return true;
    }
    locks::held_elsewhere(&locks::note_lock_path(dir, id))
}

/// When the app wants a tick to try a held note again.
pub fn deadline(app: &App) -> Option<u64> {
    read_only(app).then_some(app.note_lock.retry_at)
}

/// Called after every event: the lock follows the open note, a held note is tried again, and a
/// read-only note's text is kept as the store has it.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    let Some(dir) = dir() else { return };
    let open_id = app.note.as_ref().map(|open| open.id.clone());
    // Left the note (or another one is open): let it go.
    if app.note_lock.held.as_ref().is_some_and(|(id, _)| Some(id) != open_id.as_ref()) {
        app.note_lock.held = None;
    }
    if app.note_lock.read_only.as_ref().is_some_and(|id| Some(id) != open_id.as_ref()) {
        app.note_lock.read_only = None;
    }
    let Some(id) = open_id else { return };
    let holding = app.note_lock.held.as_ref().is_some_and(|(held, _)| *held == id);
    let waiting = app.note_lock.read_only.as_deref() == Some(id.as_str());
    if !holding && (!waiting || app.now >= app.note_lock.retry_at) {
        match locks::try_lock(&locks::note_lock_path(dir, &id)) {
            Ok(Some(lock)) => {
                app.note_lock.held = Some((id.clone(), lock));
                // The list may be half a second behind another app's last save: read it now,
                // so the note is edited from what the store has (taken while nothing is typed).
                commands.push(Command::Store(StoreRequest::Load));
                if waiting {
                    app.note_lock.read_only = None;
                    toast::success(app, EDITABLE);
                    app.request_draw();
                }
            }
            Ok(None) => {
                if !waiting {
                    // The status row says so while the note is open (`screens::rows`).
                    app.note_lock.read_only = Some(id.clone());
                    app.request_draw();
                }
                app.note_lock.retry_at = app.now + RETRY_MS;
            }
            // A locks directory that cannot be used never makes a note read-only.
            Err(_) => {}
        }
    }
    if read_only(app) {
        keep_as_stored(app);
    }
    drop_refused(app, commands);
}

/// A read-only note's text is the store's: anything that changed it here (a key, a paste, a
/// click on a task box, a refine landing) is put back, and Insert mode is left.
fn keep_as_stored(app: &mut App) {
    let Some(open) = app.note.as_ref() else { return };
    let Some(stored) = app.notes.iter().find(|note| note.id == open.id).map(|note| note.content.clone())
    else {
        return;
    };
    let changed = open.editor.text() != stored || open.dirty_at.is_some() || open.in_flight.is_some();
    let typing = matches!(
        app.vim.engine.mode(),
        raven_core::vim::ModeView::Insert | raven_core::vim::ModeView::Replace
    );
    if !changed && !typing {
        return;
    }
    if typing && let Some(open) = app.note.as_mut() {
        let _ = app.vim.engine.feed(&mut open.editor, raven_core::vim::Key::Esc);
    }
    if let Some(open) = app.note.as_mut()
        && (open.editor.text() != stored || open.dirty_at.is_some() || open.in_flight.is_some())
    {
        crate::app::put_back(open, &stored);
        // The engine's cursor goes where the editor's is in the text as it is again.
        let head = open.editor.selection().head.min(open.editor.len_chars());
        app.vim.engine.sync_cursor(&open.editor, head);
    }
    crate::vim_editor::sync_editor(app);
    toast::error(app, REFUSED);
}

/// Store requests that would change a note another app holds are not sent.
fn drop_refused(app: &mut App, commands: &mut Vec<Command>) {
    let mut refused = false;
    let mut checked: Vec<(String, bool)> = Vec::new();
    commands.retain(|command| {
        let id = match command {
            Command::Store(
                StoreRequest::Save { id, .. }
                | StoreRequest::Rename { id, .. }
                | StoreRequest::Trash { id }
                | StoreRequest::SetPublic { id, .. }
                | StoreRequest::DeleteForever { id }
                | StoreRequest::SaveUndo { id, .. },
            ) => id.clone(),
            _ => return true,
        };
        let held = match checked.iter().find(|(seen, _)| *seen == id) {
            Some((_, held)) => *held,
            None => {
                let held = held_elsewhere(app, &id);
                checked.push((id.clone(), held));
                held
            }
        };
        if held && !matches!(command, Command::Store(StoreRequest::SaveUndo { .. })) {
            refused = true;
        }
        !held
    });
    if refused {
        toast::error(app, REFUSED);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_status_line_says_where_the_note_is() {
        assert!(READ_ONLY.contains("another raven-tui") && READ_ONLY.contains("read-only"));
    }
}
