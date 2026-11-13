//! The local mirror schema — a port of `shared/notesEngine/src/local/schema.ts`.
//!
//! Same statements, same order, same `PRAGMA user_version` bookkeeping, so a database written
//! here is one the TypeScript clients would accept and the other way round. The test at the
//! bottom compares the text of every migration, and the tables they build, with what the
//! TypeScript produces (`golden/expected/schema.json`). When the TypeScript adds v5 that test
//! fails until the port follows.

use raven_core::titles::{TitleKind, backfill_titles_sql};
use rusqlite::Connection;

use crate::{Result, StoreError};

/// The schema version this build writes.
pub const SCHEMA_VERSION: i64 = 4;

/// v1 — notes + files mirror + sync cursor bookkeeping.
const V1: &str = "
  CREATE TABLE IF NOT EXISTS notes (
    id         TEXT PRIMARY KEY,
    content    TEXT NOT NULL DEFAULT '',
    is_pinned  INTEGER NOT NULL DEFAULT 0,
    is_deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    dirty      INTEGER NOT NULL DEFAULT 1
  );
  CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes(updated_at);

  CREATE TABLE IF NOT EXISTS files (
    id             TEXT PRIMARY KEY,
    name           TEXT NOT NULL,
    ext            TEXT NOT NULL DEFAULT 'bin',
    mime_type      TEXT NOT NULL DEFAULT 'application/octet-stream',
    size_bytes     INTEGER NOT NULL DEFAULT 0,
    has_thumbnail  INTEGER NOT NULL DEFAULT 0,
    is_pinned      INTEGER NOT NULL DEFAULT 0,
    is_deleted     INTEGER NOT NULL DEFAULT 0,
    storage_cached INTEGER NOT NULL DEFAULT 0,
    created_at     TEXT NOT NULL,
    updated_at     TEXT NOT NULL,
    dirty          INTEGER NOT NULL DEFAULT 1,
    blob_dirty     INTEGER NOT NULL DEFAULT 0
  );
  CREATE INDEX IF NOT EXISTS idx_files_updated ON files(updated_at);

  CREATE TABLE IF NOT EXISTS sync_state (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );
  ";

/// Every migration, oldest first. Index `i` takes the database from version `i` to `i + 1`.
pub fn migrations() -> Vec<String> {
    vec![
        V1.to_owned(),
        // v2 — a title is independent of the Markdown body.
        format!(
            "ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT '';\n   {}\n   DELETE FROM sync_state WHERE key = 'delta_cursor';",
            backfill_titles_sql(TitleKind::Note)
        ),
        // v3 — the last acknowledged edit clock detects simultaneous device edits.
        "ALTER TABLE notes ADD COLUMN base_updated_at TEXT;\n   UPDATE notes SET base_updated_at = updated_at WHERE dirty = 0;\n   DELETE FROM sync_state WHERE key = 'revision_cursor';"
            .to_owned(),
        // v4 (WAB-45) — a note is private until published. Dropping the cursor re-pulls every
        // row so the server's flag lands on this device.
        "ALTER TABLE notes ADD COLUMN is_public INTEGER NOT NULL DEFAULT 0;\n   DELETE FROM sync_state WHERE key = 'revision_cursor';"
            .to_owned(),
    ]
}

pub fn user_version(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("PRAGMA user_version", [], |row| row.get(0))?)
}

/// Runs every migration whose index is at or above the stored `user_version`, like the
/// TypeScript `migrate`. Each step and its version bump commit together, so a crash between
/// them cannot replay an `ALTER TABLE`. A database from a newer build is refused, not touched.
pub fn migrate(conn: &mut Connection) -> Result<()> {
    let version = user_version(conn)?;
    if version > SCHEMA_VERSION {
        return Err(StoreError::NewerSchema { found: version, known: SCHEMA_VERSION });
    }
    for (i, migration) in migrations().iter().enumerate().skip(version as usize) {
        let tx = conn.transaction()?;
        tx.execute_batch(migration)?;
        // PRAGMA cannot take a parameter; `i` is an index into the array above.
        tx.execute_batch(&format!("PRAGMA user_version = {}", i + 1))?;
        tx.commit()?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use serde_json::{Map, Value, json};

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../golden/expected/schema.json"))
            .expect("golden file parses")
    }

    fn sql_value(value: rusqlite::types::ValueRef<'_>) -> Value {
        use rusqlite::types::ValueRef;
        match value {
            ValueRef::Null => Value::Null,
            ValueRef::Integer(n) => json!(n),
            ValueRef::Real(n) => json!(n),
            ValueRef::Text(text) => json!(String::from_utf8_lossy(text)),
            ValueRef::Blob(_) => panic!("no blobs in this schema"),
        }
    }

    /// Rows as JSON objects in column order, the shape node:sqlite returns.
    fn rows(conn: &Connection, sql: &str) -> Vec<Value> {
        let mut statement = conn.prepare(sql).expect("prepares");
        let names: Vec<String> = statement.column_names().map(str::to_owned).collect();
        statement
            .query_map([], |row| {
                let mut object = Map::new();
                for (i, name) in names.iter().enumerate() {
                    object.insert(name.clone(), sql_value(row.get_ref(i)?));
                }
                Ok(Value::Object(object))
            })
            .expect("queries")
            .map(|row| row.expect("row"))
            .collect()
    }

    fn names(conn: &Connection, kind: &str) -> Vec<String> {
        rows(
            conn,
            &format!("SELECT name FROM sqlite_master WHERE type = '{kind}' AND name NOT LIKE 'sqlite_%' ORDER BY name"),
        )
        .into_iter()
        .map(|row| row["name"].as_str().expect("name").to_owned())
        .collect()
    }

    /// The same description `golden/generate.ts` writes for the TypeScript-built database.
    fn describe(conn: &Connection) -> Value {
        let tables: Map<String, Value> = names(conn, "table")
            .into_iter()
            .map(|table| {
                let info = rows(conn, &format!("PRAGMA table_info({table})"));
                (table, Value::Array(info))
            })
            .collect();
        let indexes: Map<String, Value> = names(conn, "index")
            .into_iter()
            .map(|index| {
                let columns = rows(conn, &format!("PRAGMA index_info({index})"));
                (index, columns.into_iter().map(|row| row["name"].clone()).collect())
            })
            .collect();
        json!({ "userVersion": user_version(conn).expect("version"), "tables": tables, "indexes": indexes })
    }

    #[test]
    fn every_migration_is_the_typescript_text() {
        let golden = golden();
        let theirs: Vec<&str> = golden["migrations"]
            .as_array()
            .expect("array")
            .iter()
            .map(|m| m.as_str().expect("text"))
            .collect();
        let ours = migrations();
        assert_eq!(ours.len(), theirs.len(), "the TypeScript has a migration this port does not");
        assert_eq!(ours.len() as i64, SCHEMA_VERSION);
        for (i, (ours, theirs)) in ours.iter().zip(theirs).enumerate() {
            assert_eq!(ours, theirs, "migration v{}", i + 1);
        }
    }

    #[test]
    fn a_fresh_database_has_the_typescript_schema() {
        let golden = golden();
        let mut conn = Connection::open_in_memory().expect("opens");
        migrate(&mut conn).expect("migrates");
        let ours = describe(&conn);
        for part in ["userVersion", "tables", "indexes"] {
            assert_eq!(ours[part], golden[part], "{part}");
        }
        assert_eq!(ours["userVersion"], json!(SCHEMA_VERSION));
    }

    #[test]
    fn an_old_database_upgrades_to_the_same_rows_as_the_typescript() {
        let golden = golden();
        let seed: Value = serde_json::from_str(include_str!("../../../golden/cases/schema.json"))
            .expect("case file parses");
        let mut conn = Connection::open_in_memory().expect("opens");
        conn.execute_batch(&format!("{}; PRAGMA user_version = 1", migrations()[0])).expect("v1");
        for (table, key) in [("notes", "notes"), ("sync_state", "sync_state")] {
            for row in seed[key].as_array().expect("rows") {
                let row = row.as_object().expect("object");
                let columns: Vec<&str> = row.keys().map(String::as_str).collect();
                let values: Vec<String> = row
                    .values()
                    .map(|value| match value {
                        Value::String(text) => format!("'{}'", text.replace('\'', "''")),
                        other => other.to_string(),
                    })
                    .collect();
                conn.execute_batch(&format!(
                    "INSERT INTO {table} ({}) VALUES ({})",
                    columns.join(", "),
                    values.join(", ")
                ))
                .expect("inserts");
            }
        }
        migrate(&mut conn).expect("migrates");
        let expected = &golden["upgraded"];
        assert_eq!(json!(user_version(&conn).expect("version")), expected["userVersion"]);
        assert_eq!(Value::Array(rows(&conn, "SELECT * FROM notes ORDER BY id")), expected["notes"]);
        assert_eq!(Value::Array(rows(&conn, "SELECT * FROM sync_state ORDER BY key")), expected["syncState"]);

        // Running it again changes nothing.
        let before = rows(&conn, "SELECT * FROM notes ORDER BY id");
        migrate(&mut conn).expect("migrates again");
        assert_eq!(rows(&conn, "SELECT * FROM notes ORDER BY id"), before);
    }

    #[test]
    fn default_titles_follow_the_typescript_cases() {
        use raven_core::titles::next_title_sql;
        let golden: Value = serde_json::from_str(include_str!("../../../golden/expected/titles.json"))
            .expect("golden file parses");
        let cases: Value = serde_json::from_str(include_str!("../../../golden/cases/titles.json"))
            .expect("case file parses");
        let expected = golden["cases"].as_array().expect("cases");
        let cases = cases.as_array().expect("cases");
        assert_eq!(cases.len(), expected.len());
        for (case, expected) in cases.iter().zip(expected) {
            let name = case["name"].as_str().expect("name");
            let kind = if case["kind"] == "hnote" { TitleKind::Hnote } else { TitleKind::Note };
            let table = format!("{}s", kind.as_str());
            let conn = Connection::open_in_memory().expect("opens");
            conn.execute_batch(&format!(
                "CREATE TABLE {table} (id TEXT PRIMARY KEY, title TEXT, created_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0)"
            ))
            .expect("creates");
            for row in case["rows"].as_array().expect("rows") {
                conn.execute(
                    &format!("INSERT INTO {table} (id, title, created_at) VALUES (?1, ?2, ?3)"),
                    rusqlite::params![row["id"].as_str(), row["title"].as_str(), row["created_at"].as_str()],
                )
                .expect("inserts");
            }
            let next: String = conn
                .query_row(&format!("SELECT {} AS title", next_title_sql(kind)), [], |row| row.get(0))
                .expect("next title");
            assert_eq!(json!(next), expected["next"], "{name}: next");
            conn.execute_batch(&backfill_titles_sql(kind)).expect("backfills");
            let after = rows(&conn, &format!("SELECT id, title, dirty FROM {table} ORDER BY id"));
            assert_eq!(Value::Array(after), expected["after"], "{name}: after backfill");
        }
    }

    #[test]
    fn a_database_from_a_newer_build_is_refused_untouched() {
        let mut conn = Connection::open_in_memory().expect("opens");
        conn.execute_batch("PRAGMA user_version = 9").expect("sets");
        let error = migrate(&mut conn).expect_err("refused");
        assert!(matches!(error, StoreError::NewerSchema { found: 9, known: SCHEMA_VERSION }), "{error}");
        assert!(names(&conn, "table").is_empty());
    }
}
