//! The store thread: the only owner of the SQLite connection. The UI thread never waits on the
//! disk — it sends a request and carries on; the answer arrives as an event, followed by a fresh
//! snapshot of the note list after any write.

use std::path::PathBuf;
use std::sync::Arc;
use std::thread::JoinHandle;

use crossbeam_channel::{Receiver, Sender};
use raven_store::{NoteWrite, Store};

use crate::event::{Event, StoreEvent, StoreRequest};

/// How often the store thread looks for commits by other connections (other raven-tui apps).
pub const WATCH_EVERY: std::time::Duration = std::time::Duration::from_millis(500);

/// Carries out one request. Pure apart from the store, so tests call it directly.
pub fn handle(store: &mut Store, request: StoreRequest) -> Vec<StoreEvent> {
    let snapshot = |store: &Store| match store.list_notes() {
        Ok(notes) => StoreEvent::Notes(Arc::new(notes)),
        Err(error) => StoreEvent::Failed(error.to_string()),
    };
    let trash = |store: &Store| match store.list_trashed_notes() {
        Ok(notes) => StoreEvent::Trashed(Arc::new(notes)),
        Err(error) => StoreEvent::Failed(error.to_string()),
    };
    let failed =
        |what: &str, error: &dyn std::fmt::Display| vec![StoreEvent::Failed(format!("{what}: {error}"))];
    match request {
        StoreRequest::Load => vec![snapshot(store), trash(store)],
        StoreRequest::Create => match store.create_note(&NoteWrite::default()) {
            Ok(note) => vec![StoreEvent::Created(note), snapshot(store)],
            Err(error) => failed("could not create a note", &error),
        },
        StoreRequest::KeepCopy { title, content } => {
            // The title the sync engine gives a text that lost to a deletion (`push.ts`).
            let title = format!("{title} (conflict copy {})", store.now_iso().replace([':', '.'], "-"));
            let copy = NoteWrite { title: Some(title), ..NoteWrite::content(&*content) };
            match store.create_note(&copy) {
                Ok(note) => vec![StoreEvent::Kept(note), snapshot(store)],
                Err(error) => vec![StoreEvent::Failed(format!("could not keep the unsaved text: {error}"))],
            }
        }
        StoreRequest::CreateTitled { title } => {
            match store.create_note(&NoteWrite { title: Some(title), ..NoteWrite::default() }) {
                Ok(note) => vec![StoreEvent::Created(note), snapshot(store)],
                Err(error) => failed("could not create a note", &error),
            }
        }
        StoreRequest::CreateForLink { title, source, revision, from, head } => {
            match store.create_note(&NoteWrite { title: Some(title), ..NoteWrite::default() }) {
                Ok(note) => {
                    vec![StoreEvent::CreatedForLink { note, source, revision, from, head }, snapshot(store)]
                }
                Err(_) => vec![StoreEvent::Failed(crate::screens::complete::CREATE_FAILED.to_owned())],
            }
        }
        StoreRequest::Rename { id, title } => {
            // `updateNote(id, { title })`: the rename and the links it rewrites are one write.
            match store.update_note(&id, &NoteWrite { title: Some(title), ..NoteWrite::default() }) {
                Ok(_) => vec![StoreEvent::Renamed, snapshot(store)],
                Err(_) => vec![StoreEvent::Failed(crate::screens::title::RENAME_FAILED.to_owned())],
            }
        }
        StoreRequest::Save { id, content, seq } => {
            match store.update_note(&id, &NoteWrite::content(&*content)) {
                Ok(Some(_)) => vec![StoreEvent::Saved { id, seq }, snapshot(store)],
                Ok(None) => {
                    vec![StoreEvent::SaveFailed { id, seq, error: "this note no longer exists".to_owned() }]
                }
                Err(error) => vec![StoreEvent::SaveFailed { id, seq, error: error.to_string() }],
            }
        }
        StoreRequest::Bookmark { id, on } => {
            match store.update_note(&id, &NoteWrite { is_bookmarked: Some(on), ..NoteWrite::default() }) {
                Ok(_) => vec![snapshot(store)],
                Err(error) => failed("could not change the bookmark", &error),
            }
        }
        StoreRequest::SetPublic { id, on } => {
            match store.update_note(&id, &NoteWrite { is_public: Some(on), ..NoteWrite::default() }) {
                Ok(_) => vec![snapshot(store)],
                Err(error) => failed("could not change the public link", &error),
            }
        }
        StoreRequest::Trash { id } => match store.delete_note(&id) {
            Ok(()) => vec![snapshot(store), trash(store)],
            Err(error) => failed("could not move the note to trash", &error),
        },
        StoreRequest::Restore { id } => match store.restore_note(&id) {
            Ok(()) => vec![snapshot(store), trash(store)],
            Err(error) => failed("could not restore the note", &error),
        },
        StoreRequest::DeleteForever { id } => match store.hard_delete_note(&id) {
            Ok(()) => {
                if let Some(dir) = store.undo_dir() {
                    raven_store::undo::remove(&dir, &id);
                }
                vec![trash(store)]
            }
            Err(error) => failed("could not delete the note", &error),
        },
        StoreRequest::SaveUndo { id, bytes } => match store.undo_dir() {
            Some(dir) => match raven_store::undo::save(&dir, &id, &bytes) {
                Ok(()) => Vec::new(),
                Err(error) => failed("could not keep the undo history", &error),
            },
            None => Vec::new(),
        },
        StoreRequest::LoadUndo { id } => {
            let bytes = store.undo_dir().and_then(|dir| raven_store::undo::load(&dir, &id));
            vec![StoreEvent::Undo { id, bytes }]
        }
    }
}

/// Starts the thread. It opens the database itself, serves requests in order and ends when the
/// request sender is dropped — so dropping the sender and joining is a flush. The thread's
/// result is the last save error, if a save failed and nothing after it succeeded.
pub fn spawn(
    db_path: PathBuf,
    requests: Receiver<StoreRequest>,
    events: Sender<Event>,
) -> JoinHandle<Option<String>> {
    std::thread::Builder::new()
        .name("store".to_owned())
        .spawn(move || {
            let mut store = match Store::open(&db_path) {
                Ok(store) => store,
                Err(error) => {
                    let message = format!("{}: {error}", db_path.display());
                    let _ = events.send(Event::Store(StoreEvent::Fatal(message.clone())));
                    return Some(message);
                }
            };
            let mut unsaved: Option<String> = None;
            // Other raven-tui apps (and this app's sync thread) write the same file: SQLite's
            // `data_version` moves when a commit came from another connection, and then the
            // list is read again (owner 2026-11-16: several apps on one data dir).
            let version = |store: &Store| -> Option<i64> {
                store.connection().query_row("PRAGMA data_version", [], |row| row.get(0)).ok()
            };
            let mut seen = version(&store);
            let kick = crate::sync::kick_path();
            let mut kicked_seen =
                kick.as_ref().and_then(|path| std::fs::metadata(path).ok()?.modified().ok());
            loop {
                let request = match requests.recv_timeout(WATCH_EVERY) {
                    Ok(request) => request,
                    Err(crossbeam_channel::RecvTimeoutError::Timeout) => {
                        let now = version(&store);
                        if now != seen {
                            seen = now;
                            for event in handle(&mut store, StoreRequest::Load) {
                                let _ = events.send(Event::Store(event));
                            }
                        }
                        // Another raven-tui saved a note and asks the one that syncs to push.
                        let kicked =
                            kick.as_ref().and_then(|path| std::fs::metadata(path).ok()?.modified().ok());
                        if kicked != kicked_seen {
                            kicked_seen = kicked;
                            let _ = events.send(Event::Store(StoreEvent::Kicked));
                        }
                        continue;
                    }
                    Err(crossbeam_channel::RecvTimeoutError::Disconnected) => break,
                };
                for event in handle(&mut store, request) {
                    match &event {
                        StoreEvent::SaveFailed { error, .. } => {
                            unsaved = Some(format!("could not save: {error}"))
                        }
                        StoreEvent::Saved { .. } => unsaved = None,
                        _ => {}
                    }
                    // The UI may already be gone (quit); the writes above still happened.
                    let _ = events.send(Event::Store(event));
                }
            }
            unsaved
        })
        .expect("the store thread starts")
}
