//! The cases of `shared/notesEngine/src/sync/sync.test.ts`, one for one and in its order,
//! against the fake API on loopback — then the same engine against the fake's model of the
//! server (`backend/internal/sync/service.go`): two devices, conflict copies, tombstones,
//! cursors, blobs and the bearer token.
//!
//! Where the TypeScript stubs `fetch` and edits the note inside the stub, the script here
//! runs on the server's connection thread and edits through a second connection to the same
//! database file — which is how the edit really arrives in the app (the store thread writes
//! while the sync worker waits on the network).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use raven_net::{
    ApiClient, Engine, ErrorKind, HttpClient, Policy, Status, StatusStore, SyncError, count_pending,
};
use raven_store::blobs::original_rel;
use raven_store::sync_state::REVISION_CURSOR;
use raven_store::{BlobDir, NoteWrite, Secret, Store};
use raven_testkit::fake_api::{Call, Reply};
use raven_testkit::{FakeApi, TempData};
use serde_json::{Value, json};

/// One device: a data dir, its database, its blob dir, and an engine pointed at the fake.
struct Device {
    data: TempData,
    store: Store,
    engine: Engine,
    status: StatusStore,
    runtime: tokio::runtime::Runtime,
}

impl Device {
    fn new(api: &FakeApi) -> Self {
        Self::with_token(api, "")
    }

    fn with_token(api: &FakeApi, token: &str) -> Self {
        let data = TempData::new();
        let store = Store::open(&data.db_path()).expect("the database opens");
        // The guard is on for every test: a request off loopback fails the call.
        let http = HttpClient::new(Policy::LoopbackOnly).expect("client");
        let client = ApiClient::new(http, &api.url(), Secret::new(token));
        let engine = Engine::new(client, BlobDir::new(data.path().join("blobs")));
        let runtime =
            tokio::runtime::Builder::new_current_thread().enable_all().build().expect("a runtime starts");
        Self { data, store, engine, status: StatusStore::new(), runtime }
    }

    fn db_path(&self) -> PathBuf {
        self.data.db_path()
    }

    fn blobs(&self) -> BlobDir {
        BlobDir::new(self.data.path().join("blobs"))
    }

    fn push(&mut self) -> Result<bool, SyncError> {
        self.runtime.block_on(self.engine.push(&mut self.store, &mut self.status))
    }

    fn pull(&mut self) -> Result<bool, SyncError> {
        self.runtime.block_on(self.engine.pull(&mut self.store, &mut self.status))
    }

    fn sync_now(&mut self) -> Result<(), SyncError> {
        self.runtime.block_on(self.engine.sync_now(&mut self.store, &mut self.status))
    }

    fn pending(&self) -> usize {
        count_pending(&self.store).expect("counts")
    }

    fn create(&mut self, title: &str, content: &str) -> raven_core::types::Note {
        let body = NoteWrite {
            title: Some(title.to_owned()),
            content: Some(content.to_owned()),
            ..Default::default()
        };
        self.store.create_note(&body).expect("creates")
    }

    fn edit(&mut self, id: &str, content: &str) {
        self.store.update_note(id, &NoteWrite::content(content)).expect("updates").expect("the note exists");
    }

    fn content(&self, id: &str) -> Option<String> {
        self.store.get_note(id).expect("reads").map(|note| note.content)
    }

    fn cursor(&self) -> Option<String> {
        self.store.sync_state(REVISION_CURSOR).expect("reads")
    }

    fn titles(&self) -> Vec<String> {
        let mut titles: Vec<String> =
            self.store.list_notes().expect("lists").into_iter().map(|note| note.title).collect();
        titles.sort();
        titles
    }

    fn text(&self, sql: &str, arg: &str) -> Option<String> {
        self.store.connection().query_row(sql, [arg], |row| row.get(0)).expect("reads")
    }

    fn number(&self, sql: &str, arg: &str) -> i64 {
        self.store.connection().query_row(sql, [arg], |row| row.get(0)).expect("reads")
    }

    fn add_file(&mut self, id: &str, name: &str, ext: &str, mime: &str, bytes: &[u8]) {
        self.blobs().write(&original_rel(id, ext), bytes).expect("writes");
        self.store
            .connection()
            .execute(
                "INSERT INTO files(id,name,ext,mime_type,size_bytes,created_at,updated_at,dirty,blob_dirty,storage_cached)
                 VALUES (?1,?2,?3,?4,?5,'2026-09-15T04:00:00.000Z','2026-09-15T04:00:00.000Z',1,1,1)",
                rusqlite::params![id, name, ext, mime, bytes.len() as i64],
            )
            .expect("inserts");
    }
}

/// `updateNote` from the UI's side: another connection to the same file, as the store thread is.
fn edit_elsewhere(db: &Path, id: &str, content: &str) {
    // A later millisecond than the row's, as a keystroke after the push began is.
    std::thread::sleep(std::time::Duration::from_millis(3));
    let mut other = Store::open(db).expect("a second connection opens");
    other.update_note(id, &NoteWrite::content(content)).expect("updates").expect("the note exists");
}

fn is_push(call: &Call) -> bool {
    call.method == "POST" && call.path() == "/api/sync/push"
}

fn is_pull(call: &Call) -> bool {
    call.method == "GET" && call.path() == "/api/sync/pull"
}

fn pushed_notes(call: &Call) -> Vec<Value> {
    call.json()["notes"].as_array().cloned().unwrap_or_default()
}

fn remote_note(id: &str, title: &str, content: &str, at: &str) -> Value {
    json!({ "id": id, "title": title, "content": content, "isPinned": false, "isDeleted": false, "createdAt": at, "updatedAt": at })
}

const PULLED: &str = "2026-09-15T04:00:00.000Z";

// ---------------------------------------------------------------------------------------
// sync.test.ts, case for case
// ---------------------------------------------------------------------------------------

#[test]
fn an_edit_made_while_a_push_is_in_flight_remains_dirty_and_is_not_replaced_by_the_acknowledgement() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    let note = device.create("A", "First");
    let (db, id) = (device.db_path(), note.id.clone());
    api.script(move |call| {
        is_push(call).then(|| {
            let snapshot = pushed_notes(call)[0].clone();
            edit_elsewhere(&db, &id, "Typed during upload");
            Reply::data(json!({ "applied": { "notes": 1, "files": 0 }, "notes": [snapshot] }))
        })
    });
    device.push().expect("pushes");
    assert_eq!(device.content(&note.id).as_deref(), Some("Typed during upload"));
    assert_eq!(device.pending(), 1);
}

#[test]
fn a_local_edit_arriving_between_pull_reads_and_its_batch_cannot_be_overwritten_or_skipped_by_the_cursor() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    let note = device.create("A", "Original");
    device
        .store
        .connection()
        .execute("UPDATE notes SET dirty = 0 WHERE id = ?1", [&note.id])
        .expect("clears");
    let remote = json!({
        "id": note.id, "title": note.title, "content": "Remote edit", "isPinned": false, "isDeleted": false,
        "createdAt": note.created_at, "updatedAt": note.updated_at,
    });
    api.script(move |call| {
        is_pull(call).then(|| Reply::data(json!({ "cursor": "9", "notes": [remote.clone()], "files": [] })))
    });
    let id = note.id.clone();
    let Device { engine, store, status, runtime, .. } = &mut device;
    runtime
        .block_on(engine.pull_with(store, status, &mut |store| {
            store
                .connection()
                .execute(
                    "UPDATE notes SET content = ?1, dirty = 1 WHERE id = ?2",
                    ["Local edit", id.as_str()],
                )
                .expect("the local edit lands");
        }))
        .expect("pulls");
    assert_eq!(device.content(&note.id).as_deref(), Some("Local edit"));
    assert_eq!(device.cursor(), None);
}

#[test]
fn failed_sync_keeps_local_changes_and_exposes_an_error_until_a_successful_retry() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    device.create("Offline", "Keep me");
    api.set_down(true);
    assert!(device.sync_now().is_err());
    assert_eq!(device.status.status(), Status::Error);
    assert_eq!(device.status.error(), Some(ErrorKind::Other));
    assert_eq!(device.status.error_label(), Some("sync failed"));
    assert_eq!(device.pending(), 1);
    assert_eq!(device.status.last_synced_at(), None);

    api.set_down(false);
    api.script(|call| {
        if is_push(call) {
            Some(Reply::data(json!({ "applied": { "notes": 1, "files": 0 }, "notes": pushed_notes(call) })))
        } else if is_pull(call) {
            Some(Reply::data(json!({ "cursor": "1", "notes": [], "files": [] })))
        } else {
            None
        }
    });
    device.sync_now().expect("syncs");
    assert_eq!(device.status.status(), Status::Idle);
    assert_eq!(device.status.error(), None);
    assert_eq!(device.pending(), 0);
    assert!(device.status.last_synced_at().is_some());
    assert_eq!(device.cursor().as_deref(), Some("1"));
}

#[test]
fn a_missing_attachment_leaves_its_metadata_and_blob_queued_instead_of_claiming_successful_upload() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    device
        .store
        .connection()
        .execute(
            "INSERT INTO files(id,name,ext,mime_type,size_bytes,created_at,updated_at,dirty,blob_dirty) VALUES ('missing','photo.png','png','image/png',12,'2026','2026',1,1)",
            [],
        )
        .expect("inserts");
    let error = device.push().expect_err("the push fails");
    assert!(error.to_string().contains("missing from local storage"), "{error}");
    assert_eq!(api.calls().len(), 0, "nothing was sent");
    assert_eq!(device.pending(), 1);
    assert_eq!(device.status.status(), Status::Error);
}

/// WAB-226: typing while an upload is in flight left `base_updated_at` at the pulled revision,
/// so the next push looked like a concurrent edit and the server preserved this device's own
/// earlier text as a "(conflict copy …)".
#[test]
fn an_edit_typed_while_an_accepted_push_is_in_flight_advances_its_base_to_the_acknowledged_revision() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    let desktop_note = remote_note("desk", "places in nyc to visit", "Original", PULLED);
    api.script(move |call| {
        is_pull(call)
            .then(|| Reply::data(json!({ "cursor": "1", "notes": [desktop_note.clone()], "files": [] })))
    });
    device.pull().expect("pulls");
    device.edit("desk", "First phone edit");

    let pushes: Arc<Mutex<Vec<Value>>> = Arc::default();
    let (seen, db) = (Arc::clone(&pushes), device.db_path());
    api.script(move |call| {
        is_push(call).then(|| {
            let notes = pushed_notes(call);
            let mut seen = seen.lock().expect("pushes");
            seen.push(notes[0].clone());
            if seen.len() == 1 {
                edit_elsewhere(&db, "desk", "Typed during upload");
            }
            // The server applied the row verbatim.
            Reply::data(json!({ "applied": { "notes": 1, "files": 0 }, "notes": notes }))
        })
    });
    device.push().expect("pushes");
    assert_eq!(pushes.lock().expect("pushes")[0]["baseUpdatedAt"], json!(PULLED));
    assert_eq!(device.pending(), 1);
    device.push().expect("pushes");
    let pushes = pushes.lock().expect("pushes");
    assert_eq!(pushes[1]["baseUpdatedAt"], pushes[0]["updatedAt"]);
    assert_eq!(device.content("desk").as_deref(), Some("Typed during upload"));
    assert_eq!(device.pending(), 0);
}

#[test]
fn an_edit_typed_while_a_rejected_push_is_in_flight_keeps_its_base_so_the_server_preserves_the_competing_text()
 {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    let seeded = remote_note("desk", "A", "Original", PULLED);
    api.script(move |call| {
        is_pull(call).then(|| Reply::data(json!({ "cursor": "1", "notes": [seeded.clone()], "files": [] })))
    });
    device.pull().expect("pulls");
    device.edit("desk", "Phone edit");

    let pushes: Arc<Mutex<Vec<Value>>> = Arc::default();
    let (seen, db) = (Arc::clone(&pushes), device.db_path());
    api.script(move |call| {
        is_push(call).then(|| {
            let mut note = pushed_notes(call)[0].clone();
            let mut seen = seen.lock().expect("pushes");
            seen.push(note.clone());
            if seen.len() == 1 {
                edit_elsewhere(&db, "desk", "Typed during upload");
            }
            note["content"] = json!("Newer desktop text");
            note["updatedAt"] = json!("2030-01-01T00:00:00.000Z");
            Reply::data(json!({ "applied": { "notes": 0, "files": 0 }, "notes": [note] }))
        })
    });
    device.push().expect("pushes");
    assert_eq!(device.content("desk").as_deref(), Some("Typed during upload"));
    device.push().expect("pushes");
    assert_eq!(pushes.lock().expect("pushes")[1]["baseUpdatedAt"], json!(PULLED));
}

// ---------------------------------------------------------------------------------------
// The same engine against the server model: what a second device must never damage.
// ---------------------------------------------------------------------------------------

#[test]
fn a_note_travels_from_one_device_to_the_server_to_another_device_and_back() {
    let api = FakeApi::start();
    let (mut a, mut b) = (Device::new(&api), Device::new(&api));
    let note = a.create("trip", "pack");
    a.sync_now().expect("a syncs");
    assert_eq!((a.status.status(), a.pending()), (Status::Idle, 0));
    assert_eq!(api.note(&note.id).expect("on the server").content(), "pack");
    // What the server acknowledged is the base of the next edit.
    assert_eq!(
        a.text("SELECT base_updated_at FROM notes WHERE id = ?1", &note.id),
        Some(note.updated_at.clone())
    );
    assert_eq!(a.cursor(), Some(api.revision().to_string()));

    b.sync_now().expect("b syncs");
    assert_eq!(b.content(&note.id).as_deref(), Some("pack"));
    assert_eq!(b.titles(), ["trip"]);
    assert_eq!(b.pending(), 0, "a pulled row is clean");

    b.edit(&note.id, "pack, and a map");
    b.sync_now().expect("b syncs");
    a.sync_now().expect("a syncs");
    assert_eq!(a.content(&note.id).as_deref(), Some("pack, and a map"));
    assert_eq!(api.notes().len(), 1, "one note, no copies");
    let revision = Some(api.revision().to_string());
    assert_eq!((a.cursor(), b.cursor()), (revision.clone(), revision));
}

#[test]
fn a_caught_up_device_asks_only_for_what_is_newer_than_its_cursor() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    api.seed(remote_note("one", "one", "1", PULLED));
    device.sync_now().expect("syncs");
    api.seed(remote_note("two", "two", "2", "2026-09-15T05:00:00.000Z"));
    device.sync_now().expect("syncs");
    let pulls: Vec<String> = api.calls().into_iter().filter(is_pull).map(|call| call.url).collect();
    assert_eq!(pulls, ["/api/sync/pull?cursor=0", "/api/sync/pull?cursor=1"]);
    assert_eq!(device.titles(), ["one", "two"]);
    assert_eq!(device.cursor().as_deref(), Some("2"));
}

#[test]
fn two_devices_editing_the_same_note_offline_keep_both_texts_as_a_conflict_copy() {
    let api = FakeApi::start();
    let (mut a, mut b) = (Device::new(&api), Device::new(&api));
    api.seed(remote_note("shared", "plan", "Original", PULLED));
    a.sync_now().expect("a syncs");
    b.sync_now().expect("b syncs");

    // Both edit without seeing the other; a reaches the server first, b's edit is the newer one.
    a.edit("shared", "A's text");
    std::thread::sleep(std::time::Duration::from_millis(5));
    b.edit("shared", "B's text");
    a.sync_now().expect("a syncs");
    b.sync_now().expect("b syncs");

    // Last write wins the note; the displaced text survives as a copy, on the server …
    assert_eq!(api.note("shared").expect("on the server").content(), "B's text");
    let all: Vec<String> = api.notes().iter().map(|note| note.title().to_owned()).collect();
    let copies: Vec<_> =
        api.notes().into_iter().filter(|note| note.title().starts_with("plan (conflict copy ")).collect();
    assert_eq!(copies.len(), 1, "{all:?}");
    assert_eq!(all.len(), 2, "{all:?}");
    assert_eq!(copies[0].content(), "A's text");
    // … and on both devices once they have pulled.
    a.sync_now().expect("a syncs");
    for device in [&a, &b] {
        assert_eq!(device.content("shared").as_deref(), Some("B's text"));
        assert_eq!(device.content(copies[0].id()).as_deref(), Some("A's text"));
        assert_eq!(device.titles().len(), 2);
        assert_eq!(device.pending(), 0);
        assert_eq!(device.cursor(), Some(api.revision().to_string()));
    }
}

#[test]
fn an_older_edit_that_loses_to_the_server_is_kept_locally_as_a_conflict_copy_and_pushed() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    api.seed(remote_note("shared", "plan", "Original", PULLED));
    device.sync_now().expect("syncs");
    device.edit("shared", "Mine, written offline");
    // Another device's write, later on the clock than ours.
    api.seed(remote_note("shared", "plan", "Theirs, newer", "2030-01-01T00:00:00.000Z"));
    device.sync_now().expect("syncs");

    assert_eq!(device.content("shared").as_deref(), Some("Theirs, newer"));
    let titles = device.titles();
    let copy = titles.iter().find(|title| title.starts_with("plan (conflict copy ")).expect("a copy is kept");
    // `ts.replace(/[:.]/g, '-')`: 2026-11-13T02-12-58-898Z.
    let stamp = copy.trim_start_matches("plan (conflict copy ").trim_end_matches(')');
    assert_eq!(stamp.len(), 24, "{stamp}");
    assert!(!stamp.contains(':') && !stamp.contains('.'), "{stamp}");
    // The copy is an ordinary note: private, and it syncs.
    assert_eq!(
        device.text("SELECT content FROM notes WHERE title = ?1", copy).as_deref(),
        Some("Mine, written offline")
    );
    assert_eq!(device.number("SELECT is_public FROM notes WHERE title = ?1", copy), 0);
    assert_eq!(device.number("SELECT dirty FROM notes WHERE title = ?1", copy), 1);
    assert_eq!(device.status.status(), Status::Pending, "the copy waits for the next push");
    device.sync_now().expect("syncs");
    assert_eq!(device.pending(), 0);
    assert_eq!(api.notes().len(), 2);
    assert_eq!(api.note("shared").expect("on the server").content(), "Theirs, newer");
    assert_eq!(device.cursor(), Some(api.revision().to_string()));
}

#[test]
fn a_delete_travels_as_a_tombstone_and_an_edit_against_it_is_kept_as_a_copy() {
    let api = FakeApi::start();
    let (mut a, mut b) = (Device::new(&api), Device::new(&api));
    api.seed(remote_note("gone", "draft", "Original", PULLED));
    api.seed(remote_note("kept", "other", "Stays", PULLED));
    a.sync_now().expect("a syncs");
    b.sync_now().expect("b syncs");

    a.store.delete_note("gone").expect("deletes");
    a.sync_now().expect("a syncs");
    assert!(api.note("gone").expect("the row stays on the server").is_deleted());
    assert_eq!(api.notes().len(), 2, "a delete never removes a server row");

    // b pulls the tombstone: the note leaves its list, the row stays, nothing is dirty.
    b.sync_now().expect("b syncs");
    assert_eq!(b.titles(), ["other"]);
    assert_eq!(b.number("SELECT is_deleted FROM notes WHERE id = ?1", "gone"), 1);
    assert_eq!(b.pending(), 0);

    // A device that edited a note before it saw the delete keeps its text.
    let mut c = Device::new(&api);
    api.seed(remote_note("late", "late", "Original", PULLED));
    c.sync_now().expect("c syncs");
    c.edit("late", "Edited before the delete arrived");
    let mut dead = remote_note("late", "late", "Original", "2030-01-01T00:00:00.000Z");
    dead["isDeleted"] = json!(true);
    api.seed(dead);
    c.sync_now().expect("c syncs");
    assert_eq!(c.content("late"), None, "the delete won");
    let copy =
        c.titles().into_iter().find(|title| title.starts_with("late (conflict copy ")).expect("a copy");
    assert_eq!(
        c.text("SELECT content FROM notes WHERE title = ?1", &copy).as_deref(),
        Some("Edited before the delete arrived")
    );
}

#[test]
fn an_attachment_is_uploaded_before_its_row_and_downloaded_by_the_other_device() {
    let api = FakeApi::start();
    let (mut a, mut b) = (Device::new(&api), Device::new(&api));
    let bytes = b"\x89PNG not really".to_vec();
    a.add_file("pic", "photo.png", "png", "image/png", &bytes);
    a.sync_now().expect("a syncs");
    assert_eq!(a.pending(), 0);
    assert_eq!(api.blob("pic").as_deref(), Some(bytes.as_slice()));
    assert_eq!(api.file("pic").expect("the row is on the server")["name"], json!("photo.png"));
    // Blobs first: an interrupted push leaves an orphaned object, never a row without bytes.
    let order: Vec<String> = api
        .api_calls()
        .into_iter()
        .filter(|call| call.method != "GET")
        .map(|call| format!("{} {}", call.method, call.url))
        .collect();
    assert_eq!(order, ["PUT /api/sync/files/pic/blob?ext=png&mime=image%2Fpng", "POST /api/sync/push"]);

    b.sync_now().expect("b syncs");
    assert_eq!(b.text("SELECT name FROM files WHERE id = ?1", "pic").as_deref(), Some("photo.png"));
    assert_eq!(b.number("SELECT storage_cached FROM files WHERE id = ?1", "pic"), 1);
    // The proxy URL carries no extension, so the cache file is `original.bin` (as in pull.ts).
    assert_eq!(b.blobs().read(&original_rel("pic", "bin")), Some(bytes));
    assert_eq!(b.pending(), 0);
}

/// v2 V8 (the `pty/graphics.rs` flake): the server's echo of a file this device pushed has a
/// proxy URL with no extension. It must not turn the row's `pdf` into `bin` — that pointed the
/// row at `original.bin`, which does not exist, so the attachment read as "unavailable" until a
/// needless download of the same bytes finished (and stayed unavailable offline).
#[test]
fn the_echo_of_a_pushed_file_keeps_its_extension_and_its_cached_blob() {
    let api = FakeApi::start();
    let mut a = Device::new(&api);
    let bytes = b"%PDF-1.4 not really".to_vec();
    a.add_file("doc", "pages.pdf", "pdf", "application/pdf", &bytes);
    a.sync_now().expect("a pushes");
    a.sync_now().expect("a pulls its own file back");
    assert!(
        api.api_calls().iter().any(|call| is_pull(call)),
        "the file came back through a pull"
    );
    assert_eq!(a.text("SELECT ext FROM files WHERE id = ?1", "doc").as_deref(), Some("pdf"));
    assert_eq!(a.blobs().read(&original_rel("doc", "pdf")), Some(bytes));
    assert!(
        !api.api_calls().iter().any(|call| call.path().ends_with("/content")),
        "the bytes this device holds are not downloaded again"
    );
}

#[test]
fn a_download_that_fails_is_retried_by_the_next_pull_even_with_no_new_delta() {
    let api = FakeApi::start();
    let mut device = Device::new(&api);
    api.seed_file("doc", "notes.txt", "text/plain", b"hello", PULLED);
    api.script(|call| {
        call.path().ends_with("/content").then(|| Reply::error(500, "INTERNAL", "storage is down"))
    });
    device.sync_now().expect("the sync itself succeeds");
    assert_eq!(device.number("SELECT storage_cached FROM files WHERE id = ?1", "doc"), 0);
    assert_eq!(device.cursor().as_deref(), Some("1"), "the metadata cursor moved on");

    api.clear_script();
    device.sync_now().expect("syncs");
    assert_eq!(device.number("SELECT storage_cached FROM files WHERE id = ?1", "doc"), 1);
    assert_eq!(device.blobs().read(&original_rel("doc", "bin")).as_deref(), Some(b"hello".as_slice()));
}

#[test]
fn a_rejected_token_is_a_settings_problem_and_the_right_one_recovers_without_a_restart() {
    let api = FakeApi::start();
    api.require_token(Some("right-token"));
    let mut device = Device::with_token(&api, "wrong-token");
    let note = device.create("A", "Keep me");

    let error = device.sync_now().expect_err("the server says 401");
    assert_eq!(error.kind(), ErrorKind::Token);
    assert_eq!(device.status.status(), Status::Error);
    assert_eq!(device.status.error_label(), Some("api token rejected"));
    assert_eq!(device.pending(), 1, "the note stays queued");
    assert!(api.note(&note.id).is_none());
    // The token never appears in what a user or a log would see.
    assert!(!error.to_string().contains("wrong-token"), "{error}");
    assert!(!format!("{error:?}").contains("wrong-token"));
    assert!(!format!("{:?}", device.engine).contains("wrong-token"));

    device.engine.api().set_token(Secret::new("right-token"));
    device.sync_now().expect("syncs");
    assert_eq!((device.status.status(), device.status.error(), device.pending()), (Status::Idle, None, 0));
    assert_eq!(api.note(&note.id).expect("on the server").content(), "Keep me");
}

#[test]
fn the_token_rides_on_every_api_call_and_an_open_server_gets_none() {
    let api = FakeApi::start();
    api.seed_file("doc", "notes.txt", "text/plain", b"hello", PULLED);
    let mut with = Device::with_token(&api, "device-token");
    with.add_file("pic", "photo.png", "png", "image/png", b"png");
    with.create("A", "x");
    with.sync_now().expect("syncs");
    let calls = api.api_calls();
    let paths: Vec<&str> = calls.iter().map(Call::path).collect();
    for expected in ["/api/sync/files/pic/blob", "/api/sync/push", "/api/sync/pull", "/api/files/doc/content"]
    {
        assert!(paths.contains(&expected), "{expected} was called: {paths:?}");
    }
    for call in &calls {
        assert_eq!(call.authorization.as_deref(), Some("Bearer device-token"), "{}", call.url);
    }

    let before = api.api_calls().len();
    let mut without = Device::new(&api);
    without.sync_now().expect("an open server syncs as before");
    let calls = api.api_calls();
    assert!(calls.len() > before);
    assert!(calls[before..].iter().all(|call| call.authorization.is_none()));
}

#[test]
fn a_server_off_loopback_is_refused_before_a_socket_opens() {
    let data = TempData::new();
    let mut store = Store::open(&data.db_path()).expect("opens");
    store.create_note(&NoteWrite::content("x")).expect("creates");
    let http = HttpClient::new(Policy::LoopbackOnly).expect("client");
    let client = ApiClient::new(http.clone(), raven_net::PROD_API_URL, Secret::new("device-token"));
    let engine = Engine::new(client, BlobDir::new(data.path().join("blobs")));
    let mut status = StatusStore::new();
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime");
    let error = runtime.block_on(engine.sync_now(&mut store, &mut status)).expect_err("refused");
    assert!(error.to_string().contains("may only reach loopback"), "{error}");
    assert_eq!(http.requests(), 0, "nothing was sent");
    assert_eq!(http.blocked().len(), 1);
    assert!(http.blocked()[0].starts_with(raven_net::PROD_API_URL), "{:?}", http.blocked());
    assert_eq!(count_pending(&store).expect("counts"), 1);
    assert_eq!(status.status(), Status::Error);
}

// ---------------------------------------------------------------------------------------
// the sync review's follow-ups: a first sync, and a device pointed at another server
// ---------------------------------------------------------------------------------------

/// Five notes, one trashed note and one attachment, all named after `prefix`.
fn populate(api: &FakeApi, prefix: &str) {
    for i in 0..5 {
        api.seed(remote_note(
            &format!("{prefix}-{i}"),
            &format!("{prefix} {i}"),
            &format!("body {i}"),
            PULLED,
        ));
    }
    let mut gone = remote_note(&format!("{prefix}-gone"), &format!("{prefix} gone"), "trashed", PULLED);
    gone["isDeleted"] = json!(true);
    api.seed(gone);
    api.seed_file(&format!("{prefix}-file"), "a.png", "image/png", b"\x89PNG bytes", PULLED);
}

/// Every note the server holds, as it would have to be restored.
fn held(api: &FakeApi) -> Vec<Value> {
    let mut notes: Vec<Value> = api.notes().into_iter().map(|note| note.wire).collect();
    notes.sort_by_key(|note| note["id"].as_str().unwrap_or_default().to_owned());
    notes
}

/// The requests that could change something on the server.
fn writes(api: &FakeApi) -> Vec<String> {
    api.calls()
        .into_iter()
        .filter(|call| call.method != "GET")
        .map(|call| format!("{} {}", call.method, call.url))
        .collect()
}

#[test]
fn the_first_sync_of_an_empty_device_pulls_everything_and_writes_nothing() {
    let api = FakeApi::start();
    populate(&api, "srv");
    let (before, revision) = (held(&api), api.revision());

    let mut device = Device::new(&api);
    for _ in 0..3 {
        device.sync_now().expect("syncs");
    }

    assert_eq!(writes(&api), [] as [&str; 0], "an empty device sent a push, an upload or a delete");
    assert_eq!(held(&api), before, "a note on the server changed");
    assert_eq!(api.revision(), revision, "the server's revision moved");
    assert_eq!(device.titles(), ["srv 0", "srv 1", "srv 2", "srv 3", "srv 4"]);
    for i in 0..5 {
        assert_eq!(device.content(&format!("srv-{i}")), Some(format!("body {i}")));
    }
    assert_eq!(
        device
            .number("SELECT COUNT(*) FROM notes WHERE is_deleted = 1 AND dirty = 0 AND id = ?1", "srv-gone"),
        1,
        "the trashed note arrives as a clean tombstone"
    );
    assert_eq!(device.number("SELECT storage_cached FROM files WHERE id = ?1", "srv-file"), 1);
    assert_eq!(device.pending(), 0);
    assert_eq!(device.cursor(), Some(revision.to_string()));
    // Once caught up, the device asks only for what is newer.
    let pulls: Vec<String> = api.calls().into_iter().filter(is_pull).map(|call| call.url).collect();
    assert!(pulls[0].ends_with("/api/sync/pull?cursor=0"), "{pulls:?}");
    assert!(pulls[2].ends_with(&format!("/api/sync/pull?cursor={revision}")), "{pulls:?}");
}

/// A device that has been syncing with `old`: caught up, with a cursor ahead of anything a
/// smaller server would report.
fn device_synced_with(old: &FakeApi) -> Device {
    populate(old, "old");
    for i in 0..20 {
        old.seed(remote_note(&format!("old-extra-{i}"), &format!("old extra {i}"), "x", PULLED));
    }
    let mut device = Device::new(old);
    device.sync_now().expect("syncs");
    assert_eq!(device.cursor(), Some(old.revision().to_string()));
    device
}

#[test]
fn a_device_pointed_at_another_server_pulls_everything_that_server_holds() {
    let old = FakeApi::start();
    let mut device = device_synced_with(&old);
    let old_calls = old.calls().len();
    let old_notes = held(&old);

    // Another server with notes of its own and a lower revision than the device's cursor.
    let new = FakeApi::start();
    populate(&new, "new");
    let (before, revision) = (held(&new), new.revision());
    assert!(revision < old.revision());

    device.engine.api().set_base(&new.url());
    device.sync_now().expect("syncs");
    device.sync_now().expect("syncs");

    // Everything the new server holds is here.
    for i in 0..5 {
        assert_eq!(device.content(&format!("new-{i}")), Some(format!("body {i}")), "new-{i}");
    }
    assert_eq!(device.number("SELECT storage_cached FROM files WHERE id = ?1", "new-file"), 1);
    assert_eq!(device.cursor(), Some(revision.to_string()));
    // Nothing was written there: the notes synced with the old server stay on this device,
    // untouched and not uploaded.
    assert_eq!(writes(&new), [] as [&str; 0]);
    assert_eq!(held(&new), before);
    assert_eq!(device.content("old-3").as_deref(), Some("body 3"));
    assert_eq!(device.number("SELECT COUNT(*) FROM notes WHERE id LIKE ?1 AND dirty = 0", "old-%"), 26);
    assert_eq!(device.pending(), 0);
    // And the old server heard nothing more.
    assert_eq!(old.calls().len(), old_calls);
    assert_eq!(held(&old), old_notes);

    // Back on the old server the same holds the other way round.
    device.engine.api().set_base(&old.url());
    device.sync_now().expect("syncs");
    assert_eq!(device.cursor(), Some(old.revision().to_string()));
    assert_eq!(writes(&old), [] as [&str; 0]);
    assert_eq!(held(&old), old_notes);
    assert_eq!(device.content("new-0").as_deref(), Some("body 0"));
}

#[test]
fn a_deletion_still_queued_for_the_old_server_is_not_sent_to_the_new_one() {
    let old = FakeApi::start();
    let mut device = device_synced_with(&old);
    // Trashed here, and the server changes before the next sync.
    device.store.delete_note("old-0").expect("deletes");
    assert_eq!(device.pending(), 1);
    let old_calls = old.calls().len();

    // The new server holds a note with that id (a copy of the old server, say).
    let new = FakeApi::start();
    populate(&new, "new");
    new.seed(remote_note("old-0", "old 0", "the new server's copy", "2026-09-16T04:00:00.000Z"));
    let before = held(&new);

    device.engine.api().set_base(&new.url());
    device.sync_now().expect("syncs");
    device.sync_now().expect("syncs");

    assert_eq!(writes(&new), [] as [&str; 0], "a deletion made against another server was sent");
    assert_eq!(held(&new), before);
    assert!(!new.note("old-0").expect("still there").is_deleted());
    // The note is back on the device, as the server it now syncs with holds it.
    assert_eq!(device.content("old-0").as_deref(), Some("the new server's copy"));
    assert_eq!(device.number("SELECT is_deleted FROM notes WHERE id = ?1", "old-0"), 0);
    assert_eq!(device.pending(), 0);
    // The old server never got the deletion either: nothing is sent to a server that was left.
    assert_eq!(old.calls().len(), old_calls);
    assert!(!old.note("old-0").expect("still there").is_deleted());
}

#[test]
fn an_edit_still_queued_for_the_old_server_reaches_the_new_one_without_losing_text_there() {
    let old = FakeApi::start();
    let mut device = device_synced_with(&old);
    device.edit("old-1", "edited before the server changed");
    let written = device.create("written offline", "never uploaded");
    let old_calls = old.calls().len();

    // The new server has another text under the id of the edited note, and notes of its own.
    let new = FakeApi::start();
    populate(&new, "new");
    new.seed(remote_note("old-1", "old 1", "the new server's text", "2026-09-16T04:00:00.000Z"));
    let before = held(&new);

    device.engine.api().set_base(&new.url());
    device.sync_now().expect("syncs");
    device.sync_now().expect("syncs");

    // What was waiting on this device is on the new server…
    assert_eq!(new.note(&written.id).expect("uploaded").content(), "never uploaded");
    assert_eq!(new.note("old-1").expect("there").content(), "edited before the server changed");
    // …and the text it took the place of is kept there as a conflict copy, as it is here.
    let copies: Vec<_> =
        new.notes().into_iter().filter(|note| note.title().contains("(conflict copy")).collect();
    assert_eq!(copies.len(), 1, "{copies:?}");
    assert_eq!(copies[0].content(), "the new server's text");
    assert!(device.titles().iter().any(|title| title.starts_with("old 1 (conflict copy")));
    // Every other note of the new server is as it was, and none is deleted.
    let after = held(&new);
    for note in before.iter().filter(|note| note["id"] != "old-1") {
        assert!(after.contains(note), "{note} changed or vanished");
    }
    assert!(new.notes().iter().all(|note| !note.is_deleted() || note.id() == "new-gone"));
    assert_eq!(old.calls().len(), old_calls);
    assert_eq!(device.pending(), 0);
}

// ---------------------------------------------------------------------------------------
// An answer that leaves a field out (review item 3)
// ---------------------------------------------------------------------------------------

/// What the TypeScript does with a pulled row without `content`, `createdAt` or `updatedAt`:
/// the insert fails on NOT NULL, the batch with it, and the cursor stays. `id` and `isDeleted`
/// are held to the same here: a tombstone read as a live note would bring a deleted note back.
const REQUIRED: [&str; 5] = ["id", "content", "createdAt", "updatedAt", "isDeleted"];

#[test]
fn a_pulled_note_missing_a_required_field_fails_the_pull_and_stores_nothing() {
    for field in REQUIRED {
        let api = FakeApi::start();
        api.seed(remote_note("kept", "Kept", "the whole text", PULLED));
        let mut device = Device::new(&api);
        device.sync_now().expect("syncs");
        let cursor = device.cursor();

        // The next delta: the same note and a new one, each without the field.
        let mut rows = vec![
            remote_note("kept", "Kept", "a newer text", "2026-09-16T04:00:00.000Z"),
            remote_note("fresh", "Fresh", "new", "2026-09-16T04:00:00.000Z"),
        ];
        for row in &mut rows {
            row.as_object_mut().expect("an object").remove(field);
        }
        api.script(move |call| {
            is_pull(call).then(|| Reply::data(json!({ "cursor": "99", "notes": rows.clone(), "files": [] })))
        });

        assert!(device.pull().is_err(), "a note without `{field}` was accepted");
        assert_eq!(device.status.status(), Status::Error, "without `{field}`");
        assert_eq!(device.status.error_label(), Some("sync failed"));
        assert_eq!(device.content("kept").as_deref(), Some("the whole text"), "without `{field}`");
        assert_eq!(device.titles(), ["Kept"], "without `{field}`");
        assert_eq!(device.number("SELECT COUNT(*) FROM notes WHERE ?1 = ?1", ""), 1, "without `{field}`");
        assert_eq!(device.cursor(), cursor, "the cursor moved past a note that was not stored");
        // Nothing was queued either: the text on the server cannot be emptied by this device.
        assert_eq!(device.pending(), 0);
        assert!(device.sync_now().is_err());
        assert_eq!(writes(&api), [] as [&str; 0], "without `{field}`");

        // A whole answer is taken as before.
        api.clear_script();
        device.sync_now().expect("syncs");
        assert_eq!(device.status.status(), Status::Idle);
        assert_eq!(device.content("kept").as_deref(), Some("the whole text"));
    }
}

#[test]
fn a_push_answer_missing_a_required_field_leaves_the_edit_queued_and_the_text_whole() {
    for field in REQUIRED {
        let api = FakeApi::start();
        let mut device = Device::new(&api);
        let note = device.create("Mine", "typed here");
        api.script(move |call| {
            is_push(call).then(|| {
                let mut rows = pushed_notes(call);
                for row in &mut rows {
                    row.as_object_mut().expect("an object").remove(field);
                }
                Reply::data(json!({ "applied": { "notes": 1, "files": 0 }, "notes": rows }))
            })
        });

        assert!(device.push().is_err(), "an answer without `{field}` was accepted");
        assert_eq!(device.status.status(), Status::Error, "without `{field}`");
        assert_eq!(device.content(&note.id).as_deref(), Some("typed here"), "without `{field}`");
        assert_eq!(device.titles(), ["Mine"], "no conflict copy of a text that never changed");
        assert_eq!(device.pending(), 1, "the edit is still queued");

        api.clear_script();
        device.sync_now().expect("syncs");
        assert_eq!(device.pending(), 0);
        assert_eq!(api.note(&note.id).expect("uploaded").content(), "typed here");
    }
}
