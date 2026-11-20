//! The local-first note repository — a port of the note half of
//! `shared/notesEngine/src/local/repo.ts`. Every read and write hits the on-device SQLite file;
//! nothing here talks to a server. Writes bump `updated_at` and set `dirty = 1`; deletes are
//! soft (`is_deleted = 1`). The sync client (P3) scans those flags.

use std::path::Path;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use raven_core::Note;
use raven_core::knowledge::{NoteIndex, rename_references};
use raven_core::time::iso_from_millis;
use raven_core::titles::{TitleKind, next_title_sql};
use rusqlite::types::Value;
use rusqlite::{Connection, OptionalExtension, Row, params, params_from_iter};

use crate::Result;
use crate::schema;

const NOTE_COLUMNS: &str = "id, title, content, is_pinned, is_public, created_at, updated_at";

/// What a create or update may set. `is_bookmarked` is stored in `is_pinned` (WAB-233).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NoteWrite {
    /// `Some("")` or blank asks for the next default title, as in the TypeScript.
    pub title: Option<String>,
    pub content: Option<String>,
    pub is_bookmarked: Option<bool>,
    pub is_public: Option<bool>,
}

impl NoteWrite {
    pub fn content(text: impl Into<String>) -> Self {
        Self { content: Some(text.into()), ..Self::default() }
    }
}

/// One open database. Owned by a single thread (the store worker in the app).
pub struct Store {
    conn: Connection,
    clock: fn() -> i64,
    last_write_ms: i64,
}

fn system_millis() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |elapsed| elapsed.as_millis() as i64)
}

fn to_note(row: &Row<'_>) -> rusqlite::Result<Note> {
    Ok(Note {
        id: row.get(0)?,
        title: row.get(1)?,
        content: row.get(2)?,
        is_bookmarked: row.get::<_, i64>(3)? == 1,
        is_public: row.get::<_, i64>(4)? == 1,
        created_at: row.get(5)?,
        updated_at: row.get(6)?,
    })
}

fn trimmed_title(title: Option<&str>) -> Option<String> {
    title.map(str::trim).filter(|title| !title.is_empty()).map(str::to_owned)
}

impl Store {
    /// Opens (creating if needed) the database file and brings it to the current schema.
    pub fn open(path: &Path) -> Result<Self> {
        let conn = Connection::open(path)?;
        // The desktop's two pragmas (`db.rs`), plus a wait instead of an error should a second
        // process ever hold the file.
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        Self::with_connection(conn)
    }

    /// Where the undo files of this database's notes live (`undo/` next to it); `None` for a
    /// database in memory.
    pub fn undo_dir(&self) -> Option<std::path::PathBuf> {
        let path = self.conn.path().filter(|path| !path.is_empty())?;
        Some(Path::new(path).parent()?.join("undo"))
    }

    pub fn open_in_memory() -> Result<Self> {
        Self::with_connection(Connection::open_in_memory()?)
    }

    fn with_connection(mut conn: Connection) -> Result<Self> {
        schema::migrate(&mut conn)?;
        Ok(Self { conn, clock: system_millis, last_write_ms: 0 })
    }

    /// Replaces the wall clock (tests).
    pub fn set_clock(&mut self, clock: fn() -> i64) {
        self.clock = clock;
    }

    pub fn connection(&self) -> &Connection {
        &self.conn
    }

    /// The TypeScript `nowISO`: strictly increasing, so two writes in the same millisecond
    /// still order.
    pub fn now_iso(&mut self) -> String {
        self.last_write_ms = (self.clock)().max(self.last_write_ms + 1);
        iso_from_millis(self.last_write_ms)
    }

    pub fn list_notes(&self) -> Result<Vec<Note>> {
        let mut statement = self.conn.prepare_cached(&format!(
            "SELECT {NOTE_COLUMNS} FROM notes WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC"
        ))?;
        let notes = statement.query_map([], to_note)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(notes)
    }

    pub fn get_note(&self, id: &str) -> Result<Option<Note>> {
        let mut statement = self
            .conn
            .prepare_cached(&format!("SELECT {NOTE_COLUMNS} FROM notes WHERE id = ?1 AND is_deleted = 0"))?;
        Ok(statement.query_row([id], to_note).optional()?)
    }

    /// A new note. Without a title it takes the next `new note (N)`, chosen inside the insert.
    pub fn create_note(&mut self, body: &NoteWrite) -> Result<Note> {
        let id = uuid::Uuid::new_v4().to_string();
        let ts = self.now_iso();
        self.conn.execute(
            &format!(
                "INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) \
                 VALUES (?1, COALESCE(?2, {}), ?3, ?4, 0, ?5, ?5, 1)",
                next_title_sql(TitleKind::Note)
            ),
            params![
                id,
                trimmed_title(body.title.as_deref()),
                body.content.as_deref().unwrap_or(""),
                i64::from(body.is_bookmarked.unwrap_or(false)),
                ts
            ],
        )?;
        Ok(self.get_note(&id)?.expect("the row was just inserted"))
    }

    /// Writes the given fields. Returns the note as stored, or `None` when it is gone.
    ///
    /// A new title also rewrites the links that name this note, in this note and in every other
    /// (`renameReferences`), exactly as the TypeScript `updateNote` does: the title write and the
    /// other notes' rewrites are one transaction, each rewritten note is an ordinary dirty row
    /// with its own stamp, and a note whose text changed since it was read is left alone
    /// (`AND content = ?`).
    pub fn update_note(&mut self, id: &str, body: &NoteWrite) -> Result<Option<Note>> {
        let mut title: Option<String> = None;
        let mut content = body.content.clone();
        // (text, stamp, id, the text it replaces)
        let mut reference_writes: Vec<(String, String, String, String)> = Vec::new();
        if let Some(asked) = &body.title {
            let all = self.list_notes()?;
            let new_title = match trimmed_title(Some(asked)) {
                Some(given) => given,
                None => self.conn.query_row(
                    &format!("SELECT {} AS title", next_title_sql(TitleKind::Note)),
                    [],
                    |row| row.get(0),
                )?,
            };
            if all.iter().any(|note| note.id == id && note.title != new_title) {
                let notes: Vec<Note> = all
                    .iter()
                    .map(|note| match &content {
                        Some(text) if note.id == id => Note { content: text.clone(), ..note.clone() },
                        _ => note.clone(),
                    })
                    .collect();
                let index = NoteIndex::build(Arc::new(notes));
                for change in rename_references(&index, id, &new_title) {
                    if change.id == id {
                        content = Some(change.content);
                    } else if let Some(before) = all.iter().find(|note| note.id == change.id) {
                        let ts = self.now_iso();
                        reference_writes.push((change.content, ts, change.id, before.content.clone()));
                    }
                }
            }
            title = Some(new_title);
        }

        let mut sets: Vec<String> = Vec::new();
        let mut args: Vec<Value> = Vec::new();
        if let Some(title) = title {
            sets.push(format!("title = COALESCE(?, {})", next_title_sql(TitleKind::Note)));
            args.push(Value::Text(title));
        }
        if let Some(content) = content {
            sets.push("content = ?".to_owned());
            args.push(Value::Text(content));
        }
        if let Some(bookmarked) = body.is_bookmarked {
            sets.push("is_pinned = ?".to_owned());
            args.push(Value::Integer(i64::from(bookmarked)));
        }
        if let Some(public) = body.is_public {
            sets.push("is_public = ?".to_owned());
            args.push(Value::Integer(i64::from(public)));
        }
        if sets.is_empty() {
            return self.get_note(id);
        }
        args.push(Value::Text(self.now_iso()));
        args.push(Value::Text(id.to_owned()));
        let transaction = self.conn.transaction()?;
        transaction.execute(
            &format!("UPDATE notes SET {}, updated_at = ?, dirty = 1 WHERE id = ?", sets.join(", ")),
            params_from_iter(args),
        )?;
        for (content, ts, note, before) in &reference_writes {
            transaction.execute(
                "UPDATE notes SET content = ?, updated_at = ?, dirty = 1 WHERE id = ? AND content = ? AND is_deleted = 0",
                params![content, ts, note, before],
            )?;
        }
        transaction.commit()?;
        self.get_note(id)
    }

    /// Moves a note to the trash.
    pub fn delete_note(&mut self, id: &str) -> Result<()> {
        let ts = self.now_iso();
        self.conn.execute(
            "UPDATE notes SET is_deleted = 1, updated_at = ?1, dirty = 1 WHERE id = ?2",
            params![ts, id],
        )?;
        Ok(())
    }

    /// The notes in the trash, most recently trashed first (`listTrashedNotes`).
    pub fn list_trashed_notes(&self) -> Result<Vec<Note>> {
        let mut statement = self.conn.prepare_cached(&format!(
            "SELECT {NOTE_COLUMNS} FROM notes WHERE is_deleted = 1 ORDER BY updated_at DESC"
        ))?;
        let notes = statement.query_map([], to_note)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(notes)
    }

    /// Brings a trashed note back into the list; it is pushed as an un-delete (`restoreNote`).
    pub fn restore_note(&mut self, id: &str) -> Result<()> {
        let ts = self.now_iso();
        self.conn.execute(
            "UPDATE notes SET is_deleted = 0, updated_at = ?1, dirty = 1 WHERE id = ?2",
            params![ts, id],
        )?;
        Ok(())
    }

    /// Removes a note from this device for good (`hardDeleteNote`): a local delete with no
    /// server round trip. The soft delete has already been pushed (or will not be: the row is
    /// gone), and the pull cursor has moved past it, so it does not come back here.
    pub fn hard_delete_note(&mut self, id: &str) -> Result<()> {
        self.conn.execute("DELETE FROM notes WHERE id = ?1", params![id])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        let mut store = Store::open_in_memory().expect("opens");
        store.set_clock(|| 1_794_535_978_898);
        store
    }

    #[test]
    fn the_trash_lists_restores_and_deletes_for_good() {
        let mut store = store();
        let a = store.create_note(&NoteWrite::content("a")).expect("creates");
        let b = store.create_note(&NoteWrite::content("b")).expect("creates");
        assert!(store.list_trashed_notes().expect("lists").is_empty());
        store.delete_note(&a.id).expect("trashes");
        store.delete_note(&b.id).expect("trashes");
        let trashed: Vec<String> =
            store.list_trashed_notes().expect("lists").into_iter().map(|note| note.id).collect();
        assert_eq!(trashed, [b.id.clone(), a.id.clone()], "most recently trashed first");
        assert!(store.list_notes().expect("lists").is_empty());

        store.restore_note(&a.id).expect("restores");
        assert_eq!(store.list_notes().expect("lists").len(), 1);
        let dirty: i64 = store
            .connection()
            .query_row("SELECT dirty FROM notes WHERE id = ?1", [&a.id], |row| row.get(0))
            .expect("the row");
        assert_eq!(dirty, 1, "a restore is pushed");

        store.hard_delete_note(&b.id).expect("deletes");
        assert!(store.list_trashed_notes().expect("lists").is_empty());
        let left: i64 =
            store.connection().query_row("SELECT COUNT(*) FROM notes", [], |row| row.get(0)).expect("count");
        assert_eq!(left, 1);
    }

    /// The first case of `titles.test.ts`.
    #[test]
    fn stores_independent_titles_and_numbers_unnamed_notes() {
        let mut store = store();
        let a = store.create_note(&NoteWrite::content("Body A")).expect("creates");
        let b = store.create_note(&NoteWrite::content("Body B")).expect("creates");
        assert_eq!([a.title.as_str(), b.title.as_str()], ["new note (1)", "new note (2)"]);

        let named = store
            .create_note(&NoteWrite {
                title: Some("Project Atlas".into()),
                content: Some("# Different body".into()),
                ..NoteWrite::default()
            })
            .expect("creates");
        assert_eq!(named.title, "Project Atlas");

        let edited = store
            .update_note(
                &named.id,
                &NoteWrite {
                    content: Some("Changed body".into()),
                    is_bookmarked: Some(true),
                    ..NoteWrite::default()
                },
            )
            .expect("updates")
            .expect("exists");
        assert_eq!(
            (edited.title.as_str(), edited.content.as_str(), edited.is_bookmarked),
            ("Project Atlas", "Changed body", true)
        );

        store
            .update_note(&named.id, &NoteWrite { title: Some("Renamed".into()), ..NoteWrite::default() })
            .expect("renames");
        let renamed = store.get_note(&named.id).expect("reads").expect("exists");
        assert_eq!((renamed.title.as_str(), renamed.content.as_str()), ("Renamed", "Changed body"));

        // A trashed note still holds its number.
        store.delete_note(&b.id).expect("deletes");
        assert_eq!(
            store
                .create_note(&NoteWrite { title: Some(" \t ".into()), ..NoteWrite::default() })
                .expect("creates")
                .title,
            "new note (3)"
        );
        store
            .update_note(&named.id, &NoteWrite { title: Some(String::new()), ..NoteWrite::default() })
            .expect("renames");
        assert_eq!(store.get_note(&named.id).expect("reads").expect("exists").title, "new note (4)");
    }

    thread_local! {
        static CASE_CLOCK: std::cell::Cell<i64> = const { std::cell::Cell::new(0) };
    }

    /// `golden/expected/rename.json` is what the TypeScript `updateNote` leaves in SQLite after
    /// each rename (similar titles, aliases, heading and block links, typed-id and Markdown
    /// file links, code and comments, trashed notes, chains). The same writes here must leave
    /// the same rows: text, title, stamp and dirty flag of every note, renamed or not.
    #[test]
    fn a_rename_leaves_the_rows_the_typescript_leaves() {
        let golden: serde_json::Value =
            serde_json::from_str(include_str!("../../../../../tui/golden/expected/rename.json"))
                .expect("golden parses");
        let cases = golden["cases"].as_array().expect("cases");
        assert!(cases.len() >= 11, "the golden file lost cases");
        let text = |value: &serde_json::Value| value.as_str().map(str::to_owned);
        for case in cases {
            let name = case["name"].as_str().expect("name");
            let clock = case["clock"].as_i64().expect("clock");
            CASE_CLOCK.set(clock);
            let mut store = Store::open_in_memory().expect("opens");
            store.set_clock(|| CASE_CLOCK.get());
            for (at, row) in case["notes"].as_array().expect("notes").iter().enumerate() {
                let made = iso_from_millis(clock - 86_400_000 + at as i64 * 1000);
                store
                    .connection()
                    .execute(
                        "INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) \
                         VALUES (?1, ?2, ?3, 0, ?4, ?5, ?5, 0)",
                        params![
                            row["id"].as_str(),
                            row["title"].as_str(),
                            row["content"].as_str(),
                            i64::from(row["deleted"].as_bool().unwrap_or(false)),
                            made
                        ],
                    )
                    .expect("inserts");
            }
            let steps =
                case["input"].as_array().expect("input").iter().zip(case["steps"].as_array().expect("steps"));
            for (number, (input, expected)) in steps.enumerate() {
                let body = NoteWrite {
                    title: text(&input["title"]),
                    content: text(&input["content"]),
                    ..NoteWrite::default()
                };
                let returned = store.update_note(input["id"].as_str().expect("id"), &body).expect("updates");
                let returned = returned.map_or(serde_json::Value::Null, |note| {
                    serde_json::json!({ "id": note.id, "title": note.title, "content": note.content, "updatedAt": note.updated_at })
                });
                assert_eq!(returned, expected["returned"], "{name}, step {number}: what the write returns");
                let mut statement = store
                    .connection()
                    .prepare(
                        "SELECT id, title, content, is_deleted, updated_at, dirty FROM notes ORDER BY id",
                    )
                    .expect("prepares");
                let rows: Vec<serde_json::Value> = statement
                    .query_map([], |row| {
                        Ok(serde_json::json!({
                            "id": row.get::<_, String>(0)?,
                            "title": row.get::<_, String>(1)?,
                            "content": row.get::<_, String>(2)?,
                            "is_deleted": row.get::<_, i64>(3)?,
                            "updated_at": row.get::<_, String>(4)?,
                            "dirty": row.get::<_, i64>(5)?,
                        }))
                    })
                    .expect("queries")
                    .collect::<rusqlite::Result<_>>()
                    .expect("reads");
                assert_eq!(
                    serde_json::Value::Array(rows),
                    expected["rows"],
                    "{name}, step {number}: the rows"
                );
            }
        }
    }

    /// The original's guard (`AND content = ?`): a note that changed between the read and the
    /// write keeps its newer text. Unreachable through one connection, so the statement is
    /// checked as written.
    #[test]
    fn a_rename_is_one_transaction_and_only_marks_what_it_rewrote() {
        let mut store = store();
        let target = store
            .create_note(&NoteWrite { title: Some("Old".into()), ..NoteWrite::default() })
            .expect("creates");
        let linking =
            store.create_note(&NoteWrite::content("see [[Old]] and [[Old#Part|alias]]")).expect("creates");
        let bystander = store.create_note(&NoteWrite::content("Old, but not a link")).expect("creates");
        store.connection().execute("UPDATE notes SET dirty = 0", []).expect("clears");

        store
            .update_note(&target.id, &NoteWrite { title: Some("New".into()), ..NoteWrite::default() })
            .expect("renames");
        let dirty = |id: &str| -> i64 {
            store
                .connection()
                .query_row("SELECT dirty FROM notes WHERE id = ?1", [id], |row| row.get(0))
                .expect("reads")
        };
        assert_eq!(
            store.get_note(&linking.id).expect("reads").expect("exists").content,
            "see [[New]] and [[New#Part|alias]]"
        );
        assert_eq!((dirty(&target.id), dirty(&linking.id), dirty(&bystander.id)), (1, 1, 0));
        let after = store.get_note(&bystander.id).expect("reads").expect("exists");
        assert_eq!((after.content.as_str(), after.updated_at), ("Old, but not a link", bystander.updated_at));
    }

    #[test]
    fn writes_mark_the_row_dirty_and_stamps_always_increase() {
        let mut store = store();
        let note = store.create_note(&NoteWrite::default()).expect("creates");
        assert_eq!(note.created_at, "2026-11-13T02:12:58.898Z");
        assert_eq!(note.updated_at, note.created_at);
        store.connection().execute("UPDATE notes SET dirty = 0", []).expect("clears");

        // The clock is frozen, yet each write is one millisecond later than the last.
        let saved =
            store.update_note(&note.id, &NoteWrite::content("hello")).expect("updates").expect("exists");
        assert_eq!(saved.updated_at, "2026-11-13T02:12:58.899Z");
        assert_eq!(saved.created_at, note.created_at);
        let dirty: i64 =
            store.connection().query_row("SELECT dirty FROM notes", [], |row| row.get(0)).expect("reads");
        assert_eq!(dirty, 1);
    }

    #[test]
    fn the_list_hides_the_trash_and_puts_bookmarks_first() {
        let mut store = store();
        let first = store
            .create_note(&NoteWrite { title: Some("first".into()), ..NoteWrite::default() })
            .expect("creates");
        let second = store
            .create_note(&NoteWrite { title: Some("second".into()), ..NoteWrite::default() })
            .expect("creates");
        let third = store
            .create_note(&NoteWrite { title: Some("third".into()), ..NoteWrite::default() })
            .expect("creates");
        store
            .update_note(&first.id, &NoteWrite { is_bookmarked: Some(true), ..NoteWrite::default() })
            .expect("bookmarks");
        store.delete_note(&second.id).expect("deletes");

        let titles: Vec<String> =
            store.list_notes().expect("lists").into_iter().map(|note| note.title).collect();
        assert_eq!(titles, ["first", "third"]);
        assert_eq!(store.get_note(&second.id).expect("reads"), None);
        assert_eq!(store.update_note(&second.id, &NoteWrite::content("x")).expect("updates"), None);
        assert!(store.get_note(&third.id).expect("reads").is_some());
    }

    #[test]
    fn a_file_on_disk_reopens_with_its_notes_and_uses_wal() {
        let dir = tempfile::tempdir().expect("temp dir");
        let path = dir.path().join("twozero.db");
        let id = {
            let mut store = Store::open(&path).expect("opens");
            store.create_note(&NoteWrite::content("kept across runs")).expect("creates").id
        };
        let store = Store::open(&path).expect("reopens");
        assert_eq!(store.get_note(&id).expect("reads").expect("exists").content, "kept across runs");
        let mode: String =
            store.connection().query_row("PRAGMA journal_mode", [], |row| row.get(0)).expect("reads");
        assert_eq!(mode, "wal");
        assert_eq!(schema::user_version(store.connection()).expect("version"), schema::SCHEMA_VERSION);
    }
}
