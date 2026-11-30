import { backfillTitlesSql } from './titles';
export const MIGRATIONS: string[] = [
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
    `ALTER TABLE notes ADD COLUMN title TEXT NOT NULL DEFAULT '';
   ${backfillTitlesSql('note')}
   DELETE FROM sync_state WHERE key = 'delta_cursor';`,
    `ALTER TABLE notes ADD COLUMN base_updated_at TEXT;
   UPDATE notes SET base_updated_at = updated_at WHERE dirty = 0;
   DELETE FROM sync_state WHERE key = 'revision_cursor';`,
    `ALTER TABLE notes ADD COLUMN is_public INTEGER NOT NULL DEFAULT 0;
   DELETE FROM sync_state WHERE key = 'revision_cursor';`,
];
