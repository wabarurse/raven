import { backfillTitlesSql } from '@notes-engine'
import { openDatabaseSync, type SQLiteDatabase } from 'expo-sqlite'

// Bumping this runs every migration whose index is >= the stored user_version.
const MIGRATIONS: string[] = [
  // v1 — initial local mirror of the server's hnotes schema, plus sync bookkeeping.
  `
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
  -- hnote_id/page_id give the push endpoint enough context for blob cleanup.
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
  `,
  // v2 — per-page template (blank white / blank dark / grid / lined).
  `
  ALTER TABLE hnote_pages ADD COLUMN template TEXT NOT NULL DEFAULT 'blank';
  `,
  // v3 — repair legacy unnamed Hnotes without changing named ones.
  backfillTitlesSql('hnote'),
]

let db: SQLiteDatabase | null = null

export function getDb(): SQLiteDatabase {
  if (db) return db
  // EXPO_PUBLIC_IS_DEV isolates dev hnote data from prod (WAB-6). Expo inlines
  // this env var at build time; this file only runs on the RN/Metro build.
  const name = process.env.EXPO_PUBLIC_IS_DEV === 'true' ? 'hnotes-dev.db' : 'hnotes.db'
  db = openDatabaseSync(name)
  db.execSync('PRAGMA journal_mode = WAL')
  db.execSync('PRAGMA foreign_keys = ON')

  const row = db.getFirstSync<{ user_version: number }>('PRAGMA user_version')
  const version = row?.user_version ?? 0
  for (let i = version; i < MIGRATIONS.length; i++) {
    const migration = MIGRATIONS[i]
    db.withTransactionSync(() => {
      db!.execSync(migration)
      db!.execSync(`PRAGMA user_version = ${i + 1}`)
    })
  }
  return db
}

export function getSyncState(key: string): string | null {
  const row = getDb().getFirstSync<{ value: string }>(
    'SELECT value FROM sync_state WHERE key = ?',
    key,
  )
  return row?.value ?? null
}

export function setSyncState(key: string, value: string): void {
  getDb().runSync(
    'INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    key,
    value,
  )
}
