//! `npm run test:tui:sync`: the Rust engine and the TypeScript engine (`shared/notesEngine`,
//! what the desktop and mobile apps run) as two devices of one real server — the Go API over
//! the throwaway `docker-compose.dev.yml` stack, on loopback, started and torn down by
//! `tui/scripts/sync-roundtrip.mjs`.
//!
//! The fake API proves the engine case by case (`tests/sync.rs`); this proves the fake did not
//! flatter it: the real server, with a second client beside it, ends up with the same notes,
//! copies, tombstones and files — and neither device is left with anything queued.
//!
//! Ignored by `cargo test`: there is no server to talk to unless the runner started one.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use raven_net::{ApiClient, Engine, ErrorKind, HttpClient, Policy, Status, StatusStore, count_pending};
use raven_store::sync_state::REVISION_CURSOR;
use raven_store::{BlobDir, NoteWrite, Secret, Store};
use raven_testkit::TempData;
use raven_testkit::dev_stack::{DevStack, by_id};
use serde_json::{Value, json};

/// This device: the Rust engine on a fresh data dir, behind the loopback guard.
struct Device {
    data: TempData,
    store: Store,
    engine: Engine,
    status: StatusStore,
    runtime: tokio::runtime::Runtime,
}

impl Device {
    fn new(stack: &DevStack) -> Self {
        Self::with_token(stack, stack.token())
    }

    fn with_token(stack: &DevStack, token: &str) -> Self {
        let data = TempData::new();
        let store = Store::open(&data.db_path()).expect("the database opens");
        let http = HttpClient::new(Policy::LoopbackOnly).expect("client");
        let client = ApiClient::new(http, stack.url(), Secret::new(token));
        let engine = Engine::new(client, BlobDir::new(data.path().join("blobs")));
        let runtime =
            tokio::runtime::Builder::new_current_thread().enable_all().build().expect("a runtime starts");
        Self { data, store, engine, status: StatusStore::new(), runtime }
    }

    fn blobs(&self) -> BlobDir {
        BlobDir::new(self.data.path().join("blobs"))
    }

    /// One run, which must succeed and must have refused nothing: every request it made went
    /// to this machine.
    fn sync(&mut self) {
        self.runtime
            .block_on(self.engine.sync_now(&mut self.store, &mut self.status))
            .expect("the terminal app's engine syncs");
        assert_eq!(self.engine.api().http().blocked(), [] as [&str; 0]);
    }

    fn pending(&self) -> usize {
        count_pending(&self.store).expect("counts")
    }

    fn create(&mut self, title: &str, content: &str) -> String {
        let body = NoteWrite {
            title: Some(title.to_owned()),
            content: Some(content.to_owned()),
            ..Default::default()
        };
        self.store.create_note(&body).expect("creates").id
    }

    fn edit(&mut self, id: &str, content: &str) {
        self.store.update_note(id, &NoteWrite::content(content)).expect("updates").expect("the note exists");
    }

    fn content(&self, id: &str) -> Option<String> {
        self.store.get_note(id).expect("reads").map(|note| note.content)
    }

    /// `(title, content)` of every listed note whose title starts with `prefix`.
    fn notes_titled(&self, prefix: &str) -> Vec<(String, String)> {
        let mut notes: Vec<(String, String)> = self
            .store
            .list_notes()
            .expect("lists")
            .into_iter()
            .filter(|note| note.title.starts_with(prefix))
            .map(|note| (note.title, note.content))
            .collect();
        notes.sort();
        notes
    }

    fn number(&self, sql: &str, arg: &str) -> i64 {
        self.store.connection().query_row(sql, [arg], |row| row.get(0)).expect("reads")
    }

    /// The cached bytes of a file, whatever extension the cache gave them.
    fn cached(&self, id: &str) -> Option<Vec<u8>> {
        let dir = self.blobs().root().join("files").join(id);
        let original = std::fs::read_dir(dir)
            .ok()?
            .filter_map(Result::ok)
            .find(|entry| entry.file_name().to_string_lossy().starts_with("original."))?;
        std::fs::read(original.path()).ok()
    }
}

/// A title no other test (or run) uses: the tests share one server.
fn unique(word: &str) -> String {
    format!("{word} {}", &uuid_like()[..8])
}

fn uuid_like() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |elapsed| elapsed.as_nanos());
    let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    format!("{:08x}{:04x}", (nanos as u64) ^ (u64::from(std::process::id()) << 20), n)
}

/// `(title, content)` of the second device's notes whose title starts with `prefix`.
fn titled(state: &Value, prefix: &str) -> Vec<(String, String)> {
    let mut notes: Vec<(String, String)> = state["notes"]
        .as_array()
        .expect("notes")
        .iter()
        .filter(|note| note["title"].as_str().is_some_and(|title| title.starts_with(prefix)))
        .map(|note| {
            (
                note["title"].as_str().unwrap_or_default().to_owned(),
                note["content"].as_str().unwrap_or_default().to_owned(),
            )
        })
        .collect();
    notes.sort();
    notes
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn a_note_travels_from_the_rust_engine_to_the_server_to_the_typescript_engine_and_back() {
    let stack = DevStack::from_env();
    let mut rust = Device::new(&stack);
    let second = stack.second_device();
    let title = unique("trip");

    let id = rust.create(&title, "pack");
    rust.sync();
    assert_eq!((rust.status.status(), rust.pending()), (Status::Idle, 0));
    let cursor = rust.store.sync_state(REVISION_CURSOR).expect("reads").expect("a cursor is kept");
    assert!(cursor.parse::<u64>().expect("the cursor is a revision") > 0, "{cursor}");

    // The other engine pulls exactly what was written.
    let state = second.sync();
    let theirs = by_id(&state["notes"], &id).expect("the note reached the second device");
    assert_eq!((theirs["title"].as_str(), theirs["content"].as_str()), (Some(title.as_str()), Some("pack")));
    assert_eq!(state["pending"], json!(0));

    // … edits it, and the edit comes back: one note on both, no copy, nothing queued.
    let state =
        second.run(json!([{ "op": "update", "id": id, "content": "pack, and a map" }, { "op": "sync" }]));
    assert_eq!(state["pending"], json!(0));
    rust.sync();
    assert_eq!(rust.content(&id).as_deref(), Some("pack, and a map"));
    assert_eq!(rust.pending(), 0);
    assert_eq!(rust.notes_titled(&title), [(title.clone(), "pack, and a map".to_owned())]);
    assert_eq!(titled(&second.sync(), &title), [(title, "pack, and a map".to_owned())]);
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn both_engines_editing_offline_keep_both_texts_and_the_newer_one_wins_the_note() {
    let stack = DevStack::from_env();
    let mut rust = Device::new(&stack);
    let second = stack.second_device();
    let title = unique("plan");
    let id = rust.create(&title, "Original");
    rust.sync();
    second.sync();

    // Neither sees the other's edit. This device reaches the server first; the second
    // device's edit is the later one, so the server keeps this device's text as a copy.
    rust.edit(&id, "the terminal's text");
    rust.sync();
    std::thread::sleep(std::time::Duration::from_millis(5));
    let state = second
        .run(json!([{ "op": "update", "id": id, "content": "the second device's text" }, { "op": "sync" }]));
    assert_eq!(state["pending"], json!(0));
    rust.sync();

    let copy_prefix = format!("{title} (conflict copy ");
    for (who, notes) in
        [("the terminal app", rust.notes_titled(&title)), ("the second device", titled(&state, &title))]
    {
        assert_eq!(notes.len(), 2, "{who}: the note and one copy: {notes:?}");
        assert_eq!(notes[0], (title.clone(), "the second device's text".to_owned()), "{who}");
        assert!(notes[1].0.starts_with(&copy_prefix), "{who}: {notes:?}");
        assert_eq!(notes[1].1, "the terminal's text", "{who}");
    }
    assert_eq!(rust.pending(), 0);
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn an_older_edit_from_the_terminal_never_replaces_the_servers_text_and_is_kept_as_a_copy() {
    let stack = DevStack::from_env();
    let mut rust = Device::new(&stack);
    let second = stack.second_device();
    let title = unique("list");
    let id = rust.create(&title, "Original");
    rust.sync();
    second.sync();

    // This device edits first and stays offline; the second device edits later and syncs.
    rust.edit(&id, "written offline in the terminal");
    std::thread::sleep(std::time::Duration::from_millis(5));
    second.run(
        json!([{ "op": "update", "id": id, "content": "newer, from the second device" }, { "op": "sync" }]),
    );

    // The stale edit is pushed and loses: the server's text is untouched, and what was typed
    // here survives as a copy that reaches the other device.
    rust.sync();
    assert_eq!(rust.content(&id).as_deref(), Some("newer, from the second device"));
    rust.sync();
    assert_eq!(rust.pending(), 0);
    let state = second.sync();
    assert_eq!(state["pending"], json!(0));

    let copy_prefix = format!("{title} (conflict copy ");
    for (who, notes) in
        [("the terminal app", rust.notes_titled(&title)), ("the second device", titled(&state, &title))]
    {
        assert_eq!(notes.len(), 2, "{who}: the note and one copy: {notes:?}");
        assert_eq!(notes[0], (title.clone(), "newer, from the second device".to_owned()), "{who}");
        assert!(notes[1].0.starts_with(&copy_prefix), "{who}: {notes:?}");
        assert_eq!(notes[1].1, "written offline in the terminal", "{who}");
    }
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn deletes_and_restores_travel_both_ways_as_tombstones() {
    let stack = DevStack::from_env();
    let mut rust = Device::new(&stack);
    let second = stack.second_device();
    let (first, other) = (unique("draft"), unique("keeper"));
    let id = rust.create(&first, "to be deleted");
    let kept = rust.create(&other, "stays");
    rust.sync();
    assert!(by_id(&second.sync()["notes"], &id).is_some());

    // Deleted here: it moves to the other device's trash, and the row is still there.
    rust.store.delete_note(&id).expect("deletes");
    rust.sync();
    let state = second.sync();
    assert!(by_id(&state["notes"], &id).is_none(), "the delete reached the second device");
    assert_eq!(by_id(&state["trash"], &id).expect("it is in the trash")["content"], json!("to be deleted"));
    assert!(by_id(&state["notes"], &kept).is_some(), "nothing else was touched");

    // Restored there: it is back here, clean.
    second.run(json!([{ "op": "restore", "id": id }, { "op": "sync" }]));
    rust.sync();
    assert_eq!(rust.content(&id).as_deref(), Some("to be deleted"));
    assert_eq!(rust.number("SELECT is_deleted FROM notes WHERE id = ?1", &id), 0);

    // Deleted there: it leaves this device's list, the row stays as a tombstone, nothing is queued.
    second.run(json!([{ "op": "delete", "id": kept }, { "op": "sync" }]));
    rust.sync();
    assert_eq!(rust.content(&kept), None);
    assert_eq!(rust.number("SELECT is_deleted FROM notes WHERE id = ?1", &kept), 1);
    assert_eq!(rust.pending(), 0);
    assert_eq!(rust.notes_titled(&first).len(), 1);
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn attachments_travel_both_ways_byte_for_byte() {
    let stack = DevStack::from_env();
    let mut rust = Device::new(&stack);
    let second = stack.second_device();

    // Every byte value, so nothing on the way can be treating the body as text.
    let mine: Vec<u8> = (0..=255u8).chain(*b"from the terminal").collect();
    let blobs = rust.blobs();
    let id = rust.store.create_file_from_bytes(&blobs, "terminal.png", "image/png", &mine).expect("creates");
    rust.sync();
    assert_eq!(rust.pending(), 0);
    let state = second.sync();
    let theirs = by_id(&state["files"], &id).expect("the file reached the second device");
    assert_eq!(theirs["name"], json!("terminal.png"));
    assert_eq!(
        BASE64.decode(theirs["base64"].as_str().expect("its bytes were downloaded")).expect("base64"),
        mine
    );

    let other: Vec<u8> = (0..=255u8).rev().chain(*b"from the second device").collect();
    let state = second.run(json!([
        { "op": "attach", "name": "second.pdf", "mime": "application/pdf", "base64": BASE64.encode(&other) },
        { "op": "sync" },
    ]));
    assert_eq!(state["pending"], json!(0));
    let their_id = state["created"][0].as_str().expect("the new file's id").to_owned();
    rust.sync();
    assert_eq!(rust.cached(&their_id), Some(other), "its bytes are here after one pull");
    // The server offers a thumbnail for every file and answers 500 for one it never made
    // (a pdf has none). Both engines then leave the row marked uncached until the next pull
    // finds the original already on disk (pull.ts: "leave uncached; retried on the next pull").
    rust.sync();
    assert_eq!(rust.number("SELECT storage_cached FROM files WHERE id = ?1", &their_id), 1);
    assert_eq!(rust.pending(), 0);
}

#[test]
#[ignore = "needs the dev stack: npm run test:tui:sync"]
fn the_real_server_rejects_a_wrong_token_and_nothing_is_lost_or_written() {
    let stack = DevStack::from_env();
    let mut rust = Device::with_token(&stack, "not-the-token");
    let title = unique("locked out");
    let id = rust.create(&title, "kept here");
    let error = rust
        .runtime
        .block_on(rust.engine.sync_now(&mut rust.store, &mut rust.status))
        .expect_err("the server refuses the token");
    assert_eq!(error.kind(), ErrorKind::Token);
    assert_eq!(rust.status.status(), Status::Error);
    // The pill adds "· check settings" (`raven-tui/tests/pty/roundtrip.rs` reads it off the screen).
    assert_eq!(rust.status.error_label(), Some("api token rejected"));
    assert_eq!(rust.pending(), 1, "the note stays queued");
    assert!(by_id(&stack.second_device().sync()["notes"], &id).is_none(), "nothing was written");

    // The right token, no restart: the same engine uploads what waited.
    rust.engine.api().set_token(Secret::new(stack.token()));
    rust.sync();
    assert_eq!(rust.pending(), 0);
    assert!(by_id(&stack.second_device().sync()["notes"], &id).is_some());
}
