import Foundation

/// The hnotes.db schema: a port of the deleted Capacitor app's src/hnotes/store.ts MIGRATIONS and
/// SCHEMA_REPAIRS. The list is identical so a db written by the Capacitor app
/// (or the Expo app before it) opens as-is, though ravenh deliberately uses a
/// fresh container and lets the server hydrate it.
enum HnoteSchema {
  /// SQL for "the next free default title" — `new hnote (N)` — evaluated
  /// inside the write statement so concurrent creations cannot collide.
  /// Port of shared/notesEngine/src/local/titles.ts nextTitleSql('hnote').
  static func nextTitleSql(_ kind: String = "hnote") -> String {
    let prefix = "new \(kind) ("
    let number = "CAST(substr(title, \(prefix.count + 1), length(title) - \(prefix.count + 1)) AS INTEGER)"
    return "(SELECT '\(prefix)' || (COALESCE(MAX(\(number)), 0) + 1) || ')' FROM \(kind)s WHERE title = '\(prefix)' || \(number) || ')')"
  }

  /// Port of titles.ts backfillTitlesSql('hnote'): stable titles for legacy
  /// unnamed rows, every existing name preserved, repaired rows marked dirty.
  static func backfillTitlesSql(_ kind: String = "hnote") -> String {
    let prefix = "new \(kind) ("
    return """
    WITH numbered AS MATERIALIZED (
      SELECT id, ROW_NUMBER() OVER (ORDER BY created_at, id) AS n FROM \(kind)s
      WHERE title IS NULL OR trim(title, char(9) || char(10) || char(13) || ' ') = ''
    ), base AS MATERIALIZED (SELECT \(nextTitleSql(kind)) AS title)
    UPDATE \(kind)s SET \(kind == "hnote" ? "dirty = 1," : "") title = '\(prefix)' ||
      (CAST(substr((SELECT title FROM base), \(prefix.count + 1)) AS INTEGER)
        + (SELECT n FROM numbered WHERE numbered.id = \(kind)s.id) - 1) || ')'
    WHERE id IN (SELECT id FROM numbered);
    """
  }

  // Bumping this runs every migration whose index is >= the stored user_version.
  // user_version is a cursor, not proof of shape (see `repairs`).
  static let migrations: [String] = [
    // v1 — initial local mirror of the server's hnotes schema, plus sync bookkeeping.
    """
    CREATE TABLE hnotes (
      id           TEXT PRIMARY KEY,
      title        TEXT,
      is_pinned    INTEGER NOT NULL DEFAULT 0,
      preview_path TEXT,
      created_at   TEXT NOT NULL,
      updated_at   TEXT NOT NULL,
      dirty        INTEGER NOT NULL DEFAULT 1
    );

    -- No UNIQUE(hnote_id, position) here on purpose: positions are resequenced in
    -- application transactions (reorder/move/duplicate), and SQLite has no
    -- deferred constraints to make in-flight swaps legal.
    CREATE TABLE hnote_pages (
      id               TEXT PRIMARY KEY,
      hnote_id         TEXT NOT NULL REFERENCES hnotes(id) ON DELETE CASCADE,
      position         INTEGER NOT NULL,
      drawing_path     TEXT,
      preview_path     TEXT,
      background_path  TEXT,
      created_at       TEXT NOT NULL,
      updated_at       TEXT NOT NULL,
      dirty            INTEGER NOT NULL DEFAULT 1,
      drawing_dirty    INTEGER NOT NULL DEFAULT 0,
      background_dirty INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX idx_pages_hnote ON hnote_pages(hnote_id, position);

    CREATE TABLE hnote_page_images (
      id            TEXT PRIMARY KEY,
      hnote_page_id TEXT NOT NULL REFERENCES hnote_pages(id) ON DELETE CASCADE,
      image_path    TEXT NOT NULL,
      x REAL NOT NULL, y REAL NOT NULL,
      width REAL NOT NULL, height REAL NOT NULL,
      rotation REAL NOT NULL DEFAULT 0,
      created_at    TEXT NOT NULL,
      updated_at    TEXT NOT NULL,
      dirty         INTEGER NOT NULL DEFAULT 1,
      image_dirty   INTEGER NOT NULL DEFAULT 1
    );
    CREATE INDEX idx_images_page ON hnote_page_images(hnote_page_id);

    -- Local hard-deletes leave a tombstone so the next push can delete server-side.
    CREATE TABLE tombstones (
      entity     TEXT NOT NULL CHECK (entity IN ('hnote','page','image')),
      id         TEXT NOT NULL,
      hnote_id   TEXT,
      page_id    TEXT,
      deleted_at TEXT NOT NULL,
      PRIMARY KEY (entity, id)
    );

    CREATE TABLE sync_state (
      key   TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
    """,
    // v2 — per-page template (blank white / blank dark / grid / lined).
    "ALTER TABLE hnote_pages ADD COLUMN template TEXT NOT NULL DEFAULT 'blank';",
    // v3 — repair legacy unnamed hnotes without changing named ones.
    backfillTitlesSql("hnote"),
    // v4 — notebook layout: 'pages' or 'infinite'. Fixed at creation. Mirrors server migration 0019_hnote_layout.
    "ALTER TABLE hnotes ADD COLUMN layout TEXT NOT NULL DEFAULT 'pages' CHECK (layout IN ('pages', 'infinite'));",
    // v5 — explicit bookmark edits are independent of the single-writer ink manifest.
    // IF NOT EXISTS: the #73 branch created this same table as its v4.
    """
    CREATE TABLE IF NOT EXISTS hnote_bookmarks (
      hnote_id TEXT PRIMARY KEY REFERENCES hnotes(id) ON DELETE CASCADE,
      value INTEGER NOT NULL,
      revision INTEGER NOT NULL DEFAULT 1
    );
    """,
    // v6 — the trash (raven's notes trash, for notebooks): a trashed notebook keeps
    // its rows and blobs on the device with `deleted_at` set until it is restored
    // or deleted forever. Local only — the server soft-deletes on the next push.
    "ALTER TABLE hnotes ADD COLUMN deleted_at TEXT;",
  ]

  /// Shape checks run after the versioned migrations, each paired with the
  /// idempotent statement that restores it. Only additive steps belong here.
  static let repairs: [(missing: String, present: String, repair: String)] = [
    (
      missing: "hnotes.layout",
      present: "SELECT 1 AS ok FROM pragma_table_info('hnotes') WHERE name = 'layout'",
      repair: migrations[3]
    ),
    (
      missing: "hnote_bookmarks",
      present: "SELECT 1 AS ok FROM sqlite_master WHERE type = 'table' AND name = 'hnote_bookmarks'",
      repair: migrations[4]
    ),
    (
      missing: "hnotes.deleted_at",
      present: "SELECT 1 AS ok FROM pragma_table_info('hnotes') WHERE name = 'deleted_at'",
      repair: migrations[5]
    ),
  ]

  /// What the next push still owes the server: dirty rows of live notebooks,
  /// tombstones and explicit bookmark edits. A trashed notebook's own unpushed
  /// edits wait for its restore (the trash's tombstone is what goes up), so
  /// they don't count — otherwise they would read as pending forever.
  static let pendingChangesSql = """
    SELECT
      (SELECT COUNT(*) FROM hnotes WHERE dirty = 1 AND deleted_at IS NULL)
      + (SELECT COUNT(*) FROM hnote_pages p JOIN hnotes h ON h.id = p.hnote_id
         WHERE h.deleted_at IS NULL AND (p.dirty = 1 OR p.drawing_dirty = 1 OR p.background_dirty = 1))
      + (SELECT COUNT(*) FROM hnote_page_images i JOIN hnote_pages p ON p.id = i.hnote_page_id JOIN hnotes h ON h.id = p.hnote_id
         WHERE h.deleted_at IS NULL AND (i.dirty = 1 OR i.image_dirty = 1))
      + (SELECT COUNT(*) FROM tombstones)
      + (SELECT COUNT(*) FROM hnote_bookmarks b JOIN hnotes h ON h.id = b.hnote_id WHERE h.deleted_at IS NULL) AS n
    """

  /// Open-time setup: WAL, foreign keys, pending migrations (each its own
  /// transaction, leaving user_version at `migrations.count`), then the repair
  /// pass so a db whose user_version lies about its shape still ends up at the
  /// current schema with every row intact. Returns the repairs it applied.
  @discardableResult
  static func migrate(_ db: SQLiteDatabase) throws -> [String] {
    try db.exec("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;")
    let version = db.userVersion
    if version < migrations.count {
      for index in version..<migrations.count {
        try db.transaction {
          try db.exec(migrations[index])
          try db.exec("PRAGMA user_version = \(index + 1)")
        }
      }
    }
    var repaired: [String] = []
    try db.transaction {
      for repair in repairs {
        if try db.get(repair.present) != nil { continue }
        NSLog("[ravenh] schema repair: %@ missing at user_version %d", repair.missing, version)
        try db.exec(repair.repair)
        repaired.append(repair.missing)
      }
    }
    return repaired
  }

  static func syncState(_ db: SQLiteDatabase, _ key: String) throws -> String? {
    try db.get("SELECT value FROM sync_state WHERE key = ?", [key])?.optString("value")
  }

  static func setSyncState(_ db: SQLiteDatabase, _ key: String, _ value: String) throws {
    try db.run("INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
  }
}

/// ISO-8601 timestamps in the exact shape JS `toISOString()` produces
/// (`2026-11-06T12:00:00.123Z`), which both the Capacitor app and the Go
/// server (RFC 3339) read and write.
enum Timestamps {
  private static let formatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  private static let plain: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  static func now() -> String { formatter.string(from: Date()) }
  static func string(_ date: Date) -> String { formatter.string(from: date) }
  static func date(_ string: String) -> Date? { formatter.date(from: string) ?? plain.date(from: string) }
}
