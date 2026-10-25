//! On-device SQLite mirror for the local-first sync engine — the Tauri port of
//! the Electron main-process `db.ts`. The shared engine (`shared/notesEngine`)
//! talks to it through the renderer's `SqlAdapter`, which invokes the commands
//! at the bottom of this file. Rows come back as JSON objects keyed by column
//! name, exactly like better-sqlite3's `.all()` / `.get()`.

use rusqlite::types::{Value as SqlValue, ValueRef};
use rusqlite::{params_from_iter, Connection};
use serde::Deserialize;
use serde_json::{Map, Number, Value};
use std::path::Path;
use std::sync::Mutex;

pub struct Db(pub Mutex<Connection>);

/// `twozero-dev.db` under `IS_DEV=true`, so dev writes never land in the
/// prod-named file (same rule as the Electron app).
pub fn file_name(is_dev: bool) -> &'static str {
    if is_dev {
        "twozero-dev.db"
    } else {
        "twozero.db"
    }
}

pub fn open(path: &Path) -> rusqlite::Result<Connection> {
    let conn = Connection::open(path)?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    conn.pragma_update(None, "foreign_keys", "ON")?;
    Ok(conn)
}

#[derive(Debug, Deserialize)]
pub struct Op {
    pub sql: String,
    #[serde(default)]
    pub params: Vec<Value>,
}

/// JS params are `string | number | null`. Integral numbers bind as INTEGER
/// (better-sqlite3 does the same), everything else as REAL / TEXT / NULL.
fn to_sql(value: &Value) -> SqlValue {
    match value {
        Value::Null => SqlValue::Null,
        Value::Bool(b) => SqlValue::Integer(*b as i64),
        Value::Number(n) => match n.as_i64() {
            Some(i) => SqlValue::Integer(i),
            None => SqlValue::Real(n.as_f64().unwrap_or(0.0)),
        },
        Value::String(s) => SqlValue::Text(s.clone()),
        other => SqlValue::Text(other.to_string()),
    }
}

fn to_json(value: ValueRef<'_>) -> Value {
    match value {
        ValueRef::Null => Value::Null,
        ValueRef::Integer(i) => Value::Number(i.into()),
        ValueRef::Real(f) => Number::from_f64(f).map(Value::Number).unwrap_or(Value::Null),
        ValueRef::Text(t) => Value::String(String::from_utf8_lossy(t).into_owned()),
        ValueRef::Blob(b) => Value::Array(b.iter().map(|x| Value::Number((*x).into())).collect()),
    }
}

/// Run `sql` and collect every row. Also used for statements that return no
/// rows (and for PRAGMAs that do), so `run` never trips over "Execute
/// returned results".
pub fn query(conn: &Connection, sql: &str, params: &[Value], limit: Option<usize>) -> rusqlite::Result<Vec<Value>> {
    let mut stmt = conn.prepare(sql)?;
    let names: Vec<String> = stmt.column_names().iter().map(|s| s.to_string()).collect();
    let mut rows = stmt.query(params_from_iter(params.iter().map(to_sql)))?;
    let mut out = Vec::new();
    while let Some(row) = rows.next()? {
        if limit.is_some_and(|max| out.len() >= max) {
            continue; // drain so the statement runs to completion
        }
        let mut obj = Map::new();
        for (i, name) in names.iter().enumerate() {
            obj.insert(name.clone(), to_json(row.get_ref(i)?));
        }
        out.push(Value::Object(obj));
    }
    Ok(out)
}

pub fn all(conn: &Connection, sql: &str, params: &[Value]) -> rusqlite::Result<Vec<Value>> {
    query(conn, sql, params, None)
}

pub fn get(conn: &Connection, sql: &str, params: &[Value]) -> rusqlite::Result<Value> {
    Ok(query(conn, sql, params, Some(1))?.into_iter().next().unwrap_or(Value::Null))
}

pub fn run(conn: &Connection, sql: &str, params: &[Value]) -> rusqlite::Result<()> {
    query(conn, sql, params, Some(0)).map(|_| ())
}

/// Apply every op in one transaction; any failure rolls the whole batch back.
pub fn batch(conn: &mut Connection, ops: &[Op]) -> rusqlite::Result<()> {
    let tx = conn.transaction()?;
    for op in ops {
        run(&tx, &op.sql, &op.params)?;
    }
    tx.commit()
}

pub fn exec_script(conn: &Connection, sql: &str) -> rusqlite::Result<()> {
    conn.execute_batch(sql)
}

fn with<T>(state: &tauri::State<'_, Db>, f: impl FnOnce(&mut Connection) -> rusqlite::Result<T>) -> Result<T, String> {
    let mut conn = state.0.lock().map_err(|e| e.to_string())?;
    f(&mut conn).map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn db_all(state: tauri::State<'_, Db>, sql: String, params: Option<Vec<Value>>) -> Result<Vec<Value>, String> {
    with(&state, |c| all(c, &sql, &params.unwrap_or_default()))
}

#[tauri::command]
pub async fn db_get(state: tauri::State<'_, Db>, sql: String, params: Option<Vec<Value>>) -> Result<Value, String> {
    with(&state, |c| get(c, &sql, &params.unwrap_or_default()))
}

#[tauri::command]
pub async fn db_run(state: tauri::State<'_, Db>, sql: String, params: Option<Vec<Value>>) -> Result<(), String> {
    with(&state, |c| run(c, &sql, &params.unwrap_or_default()))
}

#[tauri::command]
pub async fn db_batch(state: tauri::State<'_, Db>, ops: Vec<Op>) -> Result<(), String> {
    with(&state, |c| batch(c, &ops))
}

#[tauri::command]
pub async fn db_exec_script(state: tauri::State<'_, Db>, sql: String) -> Result<(), String> {
    with(&state, |c| exec_script(c, &sql))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn mem() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        exec_script(&conn, "CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT, n INTEGER, r REAL, dirty INTEGER DEFAULT 0);").unwrap();
        conn
    }

    #[test]
    fn rows_are_objects_keyed_by_column() {
        let conn = mem();
        run(&conn, "INSERT INTO notes (id, title, n, r) VALUES (?, ?, ?, ?)", &[json!("a"), json!("Alpha"), json!(3), json!(1.5)]).unwrap();
        let rows = all(&conn, "SELECT id, title, n, r, dirty FROM notes", &[]).unwrap();
        assert_eq!(rows, vec![json!({ "id": "a", "title": "Alpha", "n": 3, "r": 1.5, "dirty": 0 })]);
    }

    #[test]
    fn get_returns_null_when_nothing_matches() {
        let conn = mem();
        assert_eq!(get(&conn, "SELECT * FROM notes WHERE id = ?", &[json!("missing")]).unwrap(), Value::Null);
        // PRAGMA reads work through get, like better-sqlite3.
        assert_eq!(get(&conn, "PRAGMA user_version", &[]).unwrap(), json!({ "user_version": 0 }));
    }

    #[test]
    fn run_accepts_statements_that_return_rows() {
        let conn = mem();
        run(&conn, "PRAGMA user_version = 7", &[]).unwrap();
        run(&conn, "PRAGMA journal_mode", &[]).unwrap();
        assert_eq!(get(&conn, "PRAGMA user_version", &[]).unwrap(), json!({ "user_version": 7 }));
    }

    #[test]
    fn batch_is_atomic() {
        let mut conn = mem();
        let ops = vec![
            Op { sql: "INSERT INTO notes (id) VALUES (?)".into(), params: vec![json!("x")] },
            Op { sql: "INSERT INTO notes (id) VALUES (?)".into(), params: vec![json!("x")] }, // PK conflict
        ];
        assert!(batch(&mut conn, &ops).is_err());
        assert_eq!(all(&conn, "SELECT id FROM notes", &[]).unwrap().len(), 0);
        batch(&mut conn, &ops[..1]).unwrap();
        assert_eq!(all(&conn, "SELECT id FROM notes", &[]).unwrap().len(), 1);
    }

    #[test]
    fn null_and_upsert_params() {
        let conn = mem();
        run(&conn, "INSERT INTO notes (id, title) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET title = excluded.title", &[json!("a"), Value::Null]).unwrap();
        run(&conn, "INSERT INTO notes (id, title) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET title = excluded.title", &[json!("a"), json!("B")]).unwrap();
        assert_eq!(get(&conn, "SELECT title FROM notes", &[]).unwrap(), json!({ "title": "B" }));
    }

    #[test]
    fn open_enables_wal_and_foreign_keys() {
        let dir = tempfile::tempdir().unwrap();
        let conn = open(&dir.path().join(file_name(true))).unwrap();
        assert_eq!(get(&conn, "PRAGMA journal_mode", &[]).unwrap(), json!({ "journal_mode": "wal" }));
        assert_eq!(get(&conn, "PRAGMA foreign_keys", &[]).unwrap(), json!({ "foreign_keys": 1 }));
    }
}
