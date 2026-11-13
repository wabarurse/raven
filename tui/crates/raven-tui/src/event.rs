//! What goes into `App::update` and what comes out. `update` does no IO: it returns commands,
//! the runtime (or a test) carries them out, and results come back as events.

use std::sync::Arc;

use crossterm::event::{KeyEvent, MouseEvent};
use raven_core::Note;

#[derive(Clone, Debug)]
pub enum Event {
    Key(KeyEvent),
    Mouse(MouseEvent),
    /// A bracketed paste from the terminal.
    Paste(String),
    Resize(u16, u16),
    /// A timer the app asked for (`App::next_deadline`) came due.
    Tick,
    Store(StoreEvent),
    /// The system clipboard's text, answering [`Command::ReadClipboard`]. `None` when it cannot be read.
    Clipboard(Option<String>),
    /// Something the user should know that is not an answer to a request (the clipboard is unreachable).
    Notice(String),
    /// SIGTERM, SIGHUP, SIGINT or the terminal going away: save and leave.
    Terminate,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Command {
    Store(StoreRequest),
    /// Put text on the system clipboard.
    Copy(String),
    ReadClipboard,
    /// Keep a per-device setting (`settings.json`, under the desktop's `twozero.*` key).
    SaveSetting {
        key: &'static str,
        value: serde_json::Value,
    },
    /// Leave once every request before this one has been carried out.
    Quit,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StoreRequest {
    /// Read the note list.
    Load,
    /// Create an empty note with the next default title.
    Create,
    /// Write a note's text. `seq` comes back in the acknowledgement.
    Save { id: String, content: Arc<str>, seq: u64 },
}

#[derive(Clone, Debug)]
pub enum StoreEvent {
    /// The current list, after a load or any write.
    Notes(Arc<Vec<Note>>),
    Created(Note),
    Saved {
        id: String,
        seq: u64,
    },
    SaveFailed {
        id: String,
        seq: u64,
        error: String,
    },
    Failed(String),
    /// The database cannot be used at all; the app leaves with this message.
    Fatal(String),
}
