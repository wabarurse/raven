//! The local-first note repository — a port of the note half of
//! `shared/notesEngine/src/local/repo.ts`. Every read and write hits the on-device SQLite file;
//! nothing here talks to a server. Writes bump `updated_at` and set `dirty = 1`; deletes are
//! soft (`is_deleted = 1`). The sync client (P3) scans those flags.

use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use raven_core::Note;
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
    /// Renaming here changes the title only. The TypeScript also rewrites `[[links]]` in other
    /// notes (`renameReferences`); that needs the knowledge index, which phase 2 ports, so the
    /// rename command must go through it once it exists.
    pub fn update_note(&mut self, id: &str, body: &NoteWrite) -> Result<Option<Note>> {
        let mut sets: Vec<String> = Vec::new();
        let mut args: Vec<Value> = Vec::new();
        if let Some(title) = &body.title {
            sets.push(format!("title = COALESCE(?, {})", next_title_sql(TitleKind::Note)));
            args.push(trimmed_title(Some(title)).map_or(Value::Null, Value::Text));
        }
        if let Some(content) = &body.content {
            sets.push("content = ?".to_owned());
            args.push(Value::Text(content.clone()));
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
        self.conn.execute(
            &format!("UPDATE notes SET {}, updated_at = ?, dirty = 1 WHERE id = ?", sets.join(", ")),
            params_from_iter(args),
        )?;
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

    /// The first case of `titles.test.ts`, minus the reference rewrite that phase 2 ports.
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
