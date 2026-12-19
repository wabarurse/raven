import Foundation

/// SQLite expressions for default titles: port of
/// the former TypeScript engine's `titles.ts`. Evaluated inside the write
/// statement so simultaneous creations cannot choose the same number; trashed
/// notes count, so restoring one never introduces a duplicate default.
enum Titles {
  private static let prefix = "new note ("

  static let nextSql: String = {
    let number = "CAST(substr(title, \(prefix.count + 1), length(title) - \(prefix.count + 1)) AS INTEGER)"
    return "(SELECT '\(prefix)' || (COALESCE(MAX(\(number)), 0) + 1) || ')'\n    FROM notes WHERE title = '\(prefix)' || \(number) || ')')"
  }()

  /// Give old unnamed rows stable titles once; every existing name is kept.
  static let backfillSql: String = """
  WITH numbered AS MATERIALIZED (
      SELECT id, ROW_NUMBER() OVER (ORDER BY created_at, id) AS n FROM notes
      WHERE title IS NULL OR trim(title, char(9) || char(10) || char(13) || ' ') = ''
    ), base AS MATERIALIZED (SELECT \(nextSql) AS title)
    UPDATE notes SET  title = '\(prefix)' ||
      (CAST(substr((SELECT title FROM base), \(prefix.count + 1)) AS INTEGER)
        + (SELECT n FROM numbered WHERE numbered.id = notes.id) - 1) || ')'
    WHERE id IN (SELECT id FROM numbered);
  """
}

/// The local mirror schema: port of the former TypeScript engine's `schema.ts`
/// (`MIGRATIONS` v1–v4, same statements). `PRAGMA user_version` is the applied
/// count, identical to the other apps, so the same file opens in any of them.
///
/// Every synced row carries a client-generated UUID `id`, `updated_at` and
/// `is_deleted` (the server maps it to/from `deleted_at`). `dirty` marks
/// un-pushed local changes; for files `blob_dirty` marks bytes still to
/// upload and `storage_cached` marks bytes present locally. `purge_pending` (notes,
/// local only) marks a note the owner deleted forever: hidden everywhere, kept until
/// its delete reached the server and a pull has passed it (see `NotesRepo.hardDeleteNote`).
enum NotesSchema {
  static let migrations: [String] = [
    // v1: notes + files mirror + sync cursor bookkeeping.
    """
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
    """,
    // v2: a title is independent of the Markdown body.
    """
    ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT '';
    \(Titles.backfillSql)
    DELETE FROM sync_state WHERE key = 'delta_cursor';
    """,
    // v3: the last acknowledged edit clock detects simultaneous device edits.
    """
    ALTER TABLE notes ADD COLUMN base_updated_at TEXT;
    UPDATE notes SET base_updated_at = updated_at WHERE dirty = 0;
    DELETE FROM sync_state WHERE key = 'revision_cursor';
    """,
    // v4 (WAB-45): a note is private until published. Dropping the cursor
    // re-pulls every row so the server's flag lands on this device.
    """
    ALTER TABLE notes ADD COLUMN is_public INTEGER NOT NULL DEFAULT 0;
    DELETE FROM sync_state WHERE key = 'revision_cursor';
    """,
    // v5: "delete forever" of a note the server already knows. Local-only flag (never on
    // the wire): the row stays hidden as a tombstone until the server confirmed its delete
    // and a pull has gone past it. No cursor reset: nothing about the server's rows changed.
    """
    ALTER TABLE notes ADD COLUMN purge_pending INTEGER NOT NULL DEFAULT 0;
    """,
    // v6: which notes a push was ever attempted for (local only), written BEFORE the
    // request leaves. A note with no acknowledged push (`base_updated_at` NULL) may still
    // be on the server (the answer got lost); only a note with no mark was provably never
    // sent, and only that one may be deleted forever without telling the server. Notes
    // that are unacknowledged right now cannot be proven unsent, so they get the mark too.
    """
    CREATE TABLE IF NOT EXISTS note_push_attempts (id TEXT PRIMARY KEY);
    INSERT OR IGNORE INTO note_push_attempts (id) SELECT id FROM notes WHERE base_updated_at IS NULL;
    """,
  ]

  /// Runs every migration whose index is >= the stored `user_version`.
  static func migrate(_ db: SQLiteDatabase) throws {
    for index in db.userVersion..<migrations.count {
      try db.transaction {
        try db.exec(migrations[index])
        // PRAGMA can't be parameterized; index is a trusted array index.
        try db.exec("PRAGMA user_version = \(index + 1)")
      }
    }
  }

  // MARK: sync_state key/value

  static func syncState(_ db: SQLiteDatabase, _ key: String) throws -> String? {
    try db.get("SELECT value FROM sync_state WHERE key = ?", [key])?.optString("value")
  }

  static func setSyncState(_ db: SQLiteDatabase, _ key: String, _ value: String) throws {
    try db.run("INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
  }

  /// Rows with un-pushed changes (notes, file metadata, file bytes).
  static let pendingCountSql = """
  SELECT (SELECT COUNT(*) FROM notes WHERE dirty = 1)
       + (SELECT COUNT(*) FROM files WHERE dirty = 1 OR blob_dirty = 1) AS n
  """
}
