import { backfillTitlesSql } from './titles'
import type { SqlAdapter } from './adapter'

/**
 * Local mirror schema. Bumping the array runs every migration whose index is
 * >= the DB's stored user_version (SQLite PRAGMA — identical semantics on
 * every platform's SQLite).
 *
 * Every synced row carries client-generated UUID `id`, `updated_at`, and a
 * boolean `is_deleted` (the server maps it to/from its `deleted_at` column).
 * `dirty` marks a row with un-pushed local changes; for files `blob_dirty`
 * marks bytes that still need uploading and `storage_cached` marks bytes
 * present locally.
 */
export const MIGRATIONS: string[] = [
  // v1 — notes + files mirror + sync cursor bookkeeping.
  `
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
  `,
  // v2 — a title is independent of the Markdown body.
  `ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT '';
   ${backfillTitlesSql('note')}
   DELETE FROM sync_state WHERE key = 'delta_cursor';`,
  // v3 — the last acknowledged edit clock detects simultaneous device edits.
  `ALTER TABLE notes ADD COLUMN base_updated_at TEXT;
   UPDATE notes SET base_updated_at = updated_at WHERE dirty = 0;
   DELETE FROM sync_state WHERE key = 'revision_cursor';`,
  // v4 (WAB-45) — a note is private until published. Dropping the cursor
  // re-pulls every row so the server's flag lands on this device.
  `ALTER TABLE notes ADD COLUMN is_public INTEGER NOT NULL DEFAULT 0;
   DELETE FROM sync_state WHERE key = 'revision_cursor';`,
]

export async function migrate(sql: SqlAdapter): Promise<void> {
  const row = await sql.get<{ user_version: number }>('PRAGMA user_version')
  const version = row?.user_version ?? 0
  for (let i = version; i < MIGRATIONS.length; i++) {
    await sql.execScript(MIGRATIONS[i])
    // PRAGMA can't be parameterized; i is a trusted array index.
    await sql.execScript(`PRAGMA user_version = ${i + 1}`)
  }
}
