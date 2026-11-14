//! What goes into `App::update` and what comes out. `update` does no IO: it returns commands,
//! the runtime (or a test) carries them out, and results come back as events.

use std::sync::Arc;

use crossterm::event::{KeyEvent, MouseEvent};
use raven_core::Note;
use raven_core::app_links::LinearIssueRef;
use raven_net::{ErrorKind, Progress, Status};
use raven_store::Secret;

use crate::attach::worker::{FilesEvent, FilesRequest};
use crate::export_worker::{ExportEvent, ExportRequest};
use crate::graph::worker::{GraphEvent, GraphRequest};
use crate::index_worker::{IndexEvent, IndexRequest};
use crate::refine_worker::{RefineEvent, RefineRequest};
use crate::remote_worker::{RemoteEvent, RemoteRequest};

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
    /// News from the sync worker, or the answer to a [`Command::SaveToken`].
    Sync(SyncEvent),
    /// An answer from the index thread, with the generation of the request it answers.
    Index(IndexEvent),
    /// The graph thread's model or the positions of a frame (phase 7).
    Graph(GraphEvent),
    /// The system clipboard's text, answering [`Command::ReadClipboard`]. `None` when it cannot be read.
    Clipboard(Option<String>),
    /// Something the user should know that is not an answer to a request (the clipboard is unreachable).
    Notice(String),
    /// News from the refine thread, or the answer to a key being saved or removed (phase 10).
    Refine(RefineEvent),
    /// What became of a [`Command::Export`] (phase 10).
    Export(ExportEvent),
    /// An answer from the files thread, or what the terminal said about graphics (phase 8).
    Files(FilesEvent),
    /// An answer from the remote thread: handwritten notes, links, connections (phase 9).
    Remote(RemoteEvent),
    /// The terminal window got the focus back (`refetchOnFocus`, phase 9).
    FocusGained,
    /// SIGTERM, SIGHUP, SIGINT or the terminal going away: save and leave.
    Terminate,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Command {
    Store(StoreRequest),
    /// Work for the index thread: a new note list, or a query.
    Index(IndexRequest),
    /// Work for the graph thread: a graph to build and lay out, a node being dragged.
    Graph(GraphRequest),
    /// Open an address in the system's browser (the read-only web graph; a followed web link,
    /// K5, `Bridge.openExternal`).
    OpenUrl(String),
    /// Put text on the system clipboard.
    Copy(String),
    ReadClipboard,
    /// Keep a per-device setting (`settings.json`, under the desktop's `twozero.*` key).
    SaveSetting {
        key: &'static str,
        value: serde_json::Value,
    },
    /// Forget a per-device setting, so its default applies again.
    RemoveSetting {
        key: &'static str,
    },
    /// Keep the API token of this device (an empty one removes it) and hand it to the sync
    /// worker. Answered by [`SyncEvent::TokenSaved`].
    SaveToken(Secret),
    Sync(SyncRequest),
    /// ✦ refine (phase 10): a run for the refine thread, a cancellation, or the Anthropic key to
    /// keep or forget. Answered by [`Event::Refine`].
    Refine(RefineRequest),
    /// Export a note as PDF (phase 10): the export thread builds the HTML and prints it.
    /// Answered by [`Event::Export`].
    Export(ExportRequest),
    /// Attachments (phase 8): work for the files thread. Answered by [`Event::Files`].
    Files(FilesRequest),
    /// Work for the remote thread (phase 9): handwritten notes, links, connections. Answered
    /// by [`Event::Remote`].
    Remote(RemoteRequest),
    /// Leave once every request before this one has been carried out.
    Quit,
}

/// What the sync worker is asked to do. It serves one request at a time, in order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncRequest {
    /// One push-then-pull (`syncNow`). Ends with [`SyncEvent::Finished`].
    Run,
    /// Talk to this server from the next request on.
    SetServer(String),
    /// Send this token from the next request on.
    SetToken(Secret),
    /// The settings screen's "test connection": `/health`, then the sync API with `token`.
    Test { server: String, token: Secret },
    /// K7: ask the server for the title of the Linear issue just pasted into `note` as `link`.
    /// Answered with [`SyncEvent::LinearTitle`] when it has one.
    LinearTitle { note: String, link: String, issue: LinearIssueRef },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncEvent {
    Status(Status, Option<ErrorKind>),
    Progress(Option<Progress>),
    /// A run finished without error.
    Synced,
    /// Rows changed underneath the UI: the note list is read again.
    RemoteChanged,
    /// The run that was asked for has ended, either way.
    Finished,
    /// What "test connection" found: the sentence to show, and whether it is an error.
    Tested {
        text: String,
        error: bool,
    },
    /// The token was stored (or removed); `Err` says why it could not be.
    TokenSaved(Result<(), String>),
    /// The title of a pasted Linear issue (K7), with the request's `note`, `link` and `issue`.
    LinearTitle {
        note: String,
        link: String,
        issue: LinearIssueRef,
        title: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StoreRequest {
    /// Read the note list.
    Load,
    /// Create an empty note with the next default title.
    Create,
    /// Create a note for the `[[` completion's "create new note" (K2). It is not opened: the
    /// answer carries back where the link to it goes.
    CreateForLink { title: String, source: String, revision: u64, from: usize, head: usize },
    /// Rename a note (E13). The store rewrites the links to it in the same write (K4).
    Rename { id: String, title: String },
    /// Write a note's text. `seq` comes back in the acknowledgement.
    Save { id: String, content: Arc<str>, seq: u64 },
    /// Keep text whose note is gone as a new note, "`title` (conflict copy …)".
    KeepCopy { title: String, content: Arc<str> },
    /// Create a note with this title (the quick switcher's "create"; K3: following a link to a
    /// note that is not there); a blank one takes the next default title.
    CreateTitled { title: String },
    /// Set or remove a note's bookmark (X7).
    Bookmark { id: String, on: bool },
    /// Move a note to the trash (X7).
    Trash { id: String },
    /// Bring a note back from the trash (X8).
    Restore { id: String },
    /// Publish or unpublish a note (P1, `updateNote(id, { is_public })`).
    SetPublic { id: String, on: bool },
    /// Remove a trashed note from this device for good (X8).
    DeleteForever { id: String },
}

#[derive(Clone, Debug)]
pub enum StoreEvent {
    /// The current list, after a load or any write.
    Notes(Arc<Vec<Note>>),
    Created(Note),
    /// The note a [`StoreRequest::KeepCopy`] made.
    Kept(Note),
    /// The notes in the trash, after a load or a write that changes it.
    Trashed(Arc<Vec<Note>>),
    /// The note "create new note" asked for, and where the request said the link goes.
    CreatedForLink {
        note: Note,
        source: String,
        revision: u64,
        from: usize,
        head: usize,
    },
    /// A note was renamed, and the links to it rewritten.
    Renamed,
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
