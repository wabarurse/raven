//! A v1 data dir (`~/Library/Application Support/com.twozero.tui`) as the owner's machine has
//! it, for the migration tests (v2 plan §7 V1 acceptance): a `twozero.db` whose `-wal` still
//! holds rows that were never checkpointed (as after a crash), blobs, `settings.json` with a
//! server, tabs, positions and graph switches, an `api-token`, an Anthropic key, and the same
//! set of dev files.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use raven_store::{BlobDir, NoteWrite, Store};

/// The fixture's secrets: tests grep the new dir for them.
pub const TOKEN: &str = "tok-legacy-0123456789";
pub const DEV_TOKEN: &str = "tok-legacy-dev-0123456789";
pub const ANTHROPIC_KEY: &str = "sk-ant-legacy-0123456789";
pub const SERVER: &str = "http://127.0.0.1:47001";
pub const DEV_SERVER: &str = "http://127.0.0.1:47002";
/// The sync cursor the fixture's database has caught up to.
pub const CURSOR: &str = "4242";

/// What the fixture put where.
#[derive(Clone, Debug)]
pub struct Legacy {
    pub dir: PathBuf,
    /// Notes in the normal database, the ones only in its `-wal` included.
    pub notes: usize,
    /// Of those, the ones that are only in the `-wal`.
    pub notes_in_wal: usize,
    pub dev_notes: usize,
    /// `blobs/<rel>` → bytes, normal then dev (`blobs-dev/<rel>`).
    pub blobs: BTreeMap<String, Vec<u8>>,
}

fn store_clock() -> i64 {
    1_763_000_000_000
}

/// Writes one database to `target` with `notes` notes and a file, then `in_wal` more notes that
/// stay in the write-ahead log: the files are copied while the connection is still open, and
/// that connection was told never to checkpoint.
fn database(
    build: &Path,
    target: &Path,
    blobs: &Path,
    label: &str,
    notes: usize,
    in_wal: usize,
) -> Vec<(String, Vec<u8>)> {
    let path = build.join(format!("{label}.db"));
    let mut store = Store::open(&path).expect("the fixture store opens");
    store.set_clock(store_clock);
    let blob_dir = BlobDir::new(blobs.to_path_buf());
    for n in 0..notes {
        let text = format!(
            "{label} note {n}\n\nbody of {label} {n} with [[{label} note {}]]",
            (n + 1) % notes.max(1)
        );
        store.create_note(&NoteWrite::content(text)).expect("a note");
    }
    let bytes = format!("%PDF-1.7 {label} attachment").into_bytes();
    let id = store.create_file_from_bytes(&blob_dir, "scan.pdf", "application/pdf", &bytes).expect("a file");
    store.set_sync_state("revision_cursor", CURSOR).expect("the cursor");
    store
        .set_sync_state("sync_server", if label == "dev" { DEV_SERVER } else { SERVER })
        .expect("the server");
    let conn = store.connection();
    conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE); PRAGMA wal_autocheckpoint = 0;")
        .expect("checkpointed");
    for n in 0..in_wal {
        store
            .create_note(&NoteWrite::content(format!("{label} unflushed {n}\n\nonly in the wal")))
            .expect("a note");
    }
    for suffix in ["", "-wal", "-shm"] {
        let from = PathBuf::from(format!("{}{suffix}", path.display()));
        let to = PathBuf::from(format!("{}{suffix}", target.display()));
        if from.exists() {
            std::fs::copy(&from, &to).expect("the fixture database is copied");
        }
    }
    drop(store);
    vec![(format!("files/{id}/original.pdf"), bytes)]
}

/// Builds the v1 dir at `dir` (created).
pub fn build(dir: &Path) -> Legacy {
    std::fs::create_dir_all(dir).expect("the v1 dir");
    let build = tempfile::tempdir().expect("a build dir");
    let mut blobs = BTreeMap::new();
    for (rel, bytes) in database(build.path(), &dir.join("twozero.db"), &dir.join("blobs"), "main", 12, 3) {
        blobs.insert(format!("blobs/{rel}"), bytes);
    }
    for (rel, bytes) in
        database(build.path(), &dir.join("twozero-dev.db"), &dir.join("blobs-dev"), "dev", 2, 1)
    {
        blobs.insert(format!("blobs-dev/{rel}"), bytes);
    }
    let settings = serde_json::json!({
        "twozero.server": SERVER,
        "twozero.notes.sort": "title",
        "twozero.notes.workspace": { "tabs": [{ "kind": "note", "id": "x" }], "active": 0 },
        "twozero.notes.filesWidth": 300,
        "twozero.notes.modes": { "x": "source" },
        "twozero.notes.positions": { "x": { "anchor": 3, "head": 3, "scrollTop": 0 } },
        "twozero.graph.settings": { "tags": false, "attachments": true, "orphans": false, "labels": 1, "version": 2 },
        "twozero.tui.graphics": { "ghostty": { "graphics": "kitty" } },
        "twozero.tui.images": "halfblocks",
    });
    std::fs::write(dir.join("settings.json"), format!("{settings:#}\n")).expect("settings.json");
    std::fs::write(
        dir.join("settings-dev.json"),
        format!("{:#}\n", serde_json::json!({ "twozero.server": DEV_SERVER })),
    )
    .expect("settings-dev.json");
    std::fs::write(dir.join("api-token"), format!("{TOKEN}\n")).expect("api-token");
    std::fs::write(dir.join("api-token-dev"), format!("{DEV_TOKEN}\n")).expect("api-token-dev");
    std::fs::write(dir.join("anthropic-api-key"), format!("{ANTHROPIC_KEY}\n")).expect("the anthropic key");
    std::fs::write(dir.join("lock"), "").expect("the lock file");
    Legacy { dir: dir.to_path_buf(), notes: 15, notes_in_wal: 3, dev_notes: 3, blobs }
}

/// Every file under `dir` and its bytes, by path relative to `dir`: "the old dir is intact"
/// means this is the same before and after.
pub fn snapshot(dir: &Path) -> BTreeMap<String, Vec<u8>> {
    fn walk(root: &Path, dir: &Path, into: &mut BTreeMap<String, Vec<u8>>) {
        for entry in std::fs::read_dir(dir).expect("the dir lists").flatten() {
            let path = entry.path();
            if path.is_dir() {
                walk(root, &path, into);
            } else {
                let rel = path.strip_prefix(root).expect("inside").to_string_lossy().into_owned();
                into.insert(rel, std::fs::read(&path).expect("the file reads"));
            }
        }
    }
    let mut files = BTreeMap::new();
    walk(dir, dir, &mut files);
    files
}

fn text(value: raven_store::rusqlite::types::ValueRef<'_>) -> String {
    use raven_store::rusqlite::types::ValueRef;
    match value {
        ValueRef::Null => "NULL".to_owned(),
        ValueRef::Integer(n) => n.to_string(),
        ValueRef::Real(x) => x.to_string(),
        ValueRef::Text(bytes) => String::from_utf8_lossy(bytes).into_owned(),
        ValueRef::Blob(bytes) => format!("blob:{bytes:?}"),
    }
}

/// How many notes `db` holds without its `-wal` (read from a copy of the main file alone):
/// fewer than with it, when the log holds rows never checkpointed.
pub fn notes_without_wal(db: &Path) -> i64 {
    let scratch = tempfile::tempdir().expect("a scratch dir");
    let copy = scratch.path().join("copy.db");
    std::fs::copy(db, &copy).expect("the database is copied");
    let store = Store::open(&copy).expect("the database opens");
    store.connection().query_row("SELECT COUNT(*) FROM notes", [], |row| row.get(0)).expect("counts")
}

/// Every row of `table` as text, ordered by `id` (or `key`), for comparing two databases. Read
/// from a copy of `db` and its `-wal`, so the files themselves are never opened.
pub fn rows(db: &Path, table: &str) -> Vec<Vec<String>> {
    let scratch = tempfile::tempdir().expect("a scratch dir");
    let copy = scratch.path().join("copy.db");
    std::fs::copy(db, &copy).expect("the database is copied");
    let wal = PathBuf::from(format!("{}-wal", db.display()));
    if wal.exists() {
        std::fs::copy(&wal, scratch.path().join("copy.db-wal")).expect("the log is copied");
    }
    let conn = Store::open(&copy).expect("the database opens");
    let conn = conn.connection();
    let order = if table == "sync_state" { "key" } else { "id" };
    let mut statement = conn.prepare(&format!("SELECT * FROM {table} ORDER BY {order}")).expect("prepares");
    let columns = statement.column_count();
    statement
        .query_map([], |row| (0..columns).map(|i| row.get_ref(i).map(text)).collect::<Result<Vec<_>, _>>())
        .expect("queries")
        .collect::<Result<Vec<_>, _>>()
        .expect("reads")
}

/// A v1 dir shaped like the owner's: `twozero.db` is the 4 KB header page, and the schema and
/// all `notes` notes (about 3 KB each) are in a `-wal` that was never checkpointed; no `-shm`.
pub fn build_wal_only(dir: &Path, notes: usize) -> Legacy {
    use raven_store::rusqlite::{Connection, params};
    std::fs::create_dir_all(dir).expect("the v1 dir");
    let build = tempfile::tempdir().expect("a build dir");
    let path = build.path().join("v1.db");
    let mut conn = Connection::open(&path).expect("opens");
    conn.execute_batch("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;").expect("wal");
    raven_store::schema::migrate(&mut conn).expect("the v1 schema");
    let body = "lorem ipsum dolor sit amet ".repeat(110);
    for n in 0..notes {
        conn.execute(
            "INSERT INTO notes (id, content, title, created_at, updated_at, dirty) VALUES (?1, ?2, ?3, ?4, ?4, 1)",
            params![format!("n{n:04}"), format!("note {n}\n\n{body}"), format!("note {n}"), "2026-11-01T00:00:00.000Z"],
        )
        .expect("a note");
    }
    conn.execute("INSERT INTO sync_state (key, value) VALUES ('revision_cursor', ?1)", [CURSOR])
        .expect("cursor");
    for suffix in ["", "-wal"] {
        let from = PathBuf::from(format!("{}{suffix}", path.display()));
        std::fs::copy(&from, dir.join(format!("twozero.db{suffix}"))).expect("copied while open");
    }
    // The connection is dropped without the files above ever seeing a checkpoint.
    drop(conn);
    std::fs::write(dir.join("lock"), "").expect("the lock file");
    Legacy { dir: dir.to_path_buf(), notes, notes_in_wal: notes, dev_notes: 0, blobs: BTreeMap::new() }
}
