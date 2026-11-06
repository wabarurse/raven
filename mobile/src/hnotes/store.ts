// The handwritten-notes store's platform seams, set once at startup
// (main.ts on the device, the unit tests with node:sqlite + a temp dir).
//
// Blobs live as plain files under Documents/ — not SQLite BLOBs (drawings run
// to MBs) — with relative paths mirroring the server's MinIO key layout, so
// the sync engine derives an upload key from a local path with zero mapping:
//
//   hnotes/{hnoteId}/pages/{pageId}/drawing
//   hnotes/{hnoteId}/pages/{pageId}/preview.png
//   hnotes/{hnoteId}/pages/{pageId}/background.png
//   hnotes/{hnoteId}/pages/{pageId}/images/{imageId}.png
import { backfillTitlesSql } from '@notes-engine/local/titles'
import type { Sql } from '@mobile/lib/sql'

export type HnoteBlobs = {
  /** file:// URL of a stored blob (what native code reads). */
  url: (rel: string) => string
  /** Move (or copy) an absolute file URL into the store at `rel`. */
  importFile: (from: string, rel: string, copy: boolean) => Promise<void>
  /** Remove a file or a whole directory. */
  remove: (rel: string) => Promise<void>
  /** Move a file or directory within the store. */
  rename: (from: string, to: string) => Promise<void>
  /** Copy a file within the store; false when the source is missing. */
  copy: (from: string, to: string) => Promise<boolean>
  download: (url: string, rel: string) => Promise<void>
  /** PUT the stored bytes (skips a missing file), throwing on a non-2xx reply. */
  upload: (url: string, rel: string) => Promise<void>
}

export type HnoteStore = { sql: Sql; blobs: HnoteBlobs; randomUUID: () => string }

let store: HnoteStore | null = null

export function configureHnoteStore(next: HnoteStore): void {
  store = next
}

export function hnoteStore(): HnoteStore {
  if (!store) throw new Error('handwritten notes used before configureHnoteStore()')
  return store
}

const ROOT = 'hnotes'
export const drawingRel = (hnoteId: string, pageId: string) => `${ROOT}/${hnoteId}/pages/${pageId}/drawing`
export const previewRel = (hnoteId: string, pageId: string) => `${ROOT}/${hnoteId}/pages/${pageId}/preview.png`
export const backgroundRel = (hnoteId: string, pageId: string) => `${ROOT}/${hnoteId}/pages/${pageId}/background.png`
export const imageRel = (hnoteId: string, pageId: string, imageId: string) => `${ROOT}/${hnoteId}/pages/${pageId}/images/${imageId}.png`
export const pageDirRel = (hnoteId: string, pageId: string) => `${ROOT}/${hnoteId}/pages/${pageId}`
export const hnoteDirRel = (hnoteId: string) => `${ROOT}/${hnoteId}`

/**
 * file:// URL with a ?v= cache-buster derived from updated_at: consumers that
 * key caches on the URL string (<img>, the native page's background loader)
 * see a new URL when the blob is rewritten in place. Native file loading
 * strips the query before touching the filesystem.
 */
export function blobUrl(rel: string, version: string): string {
  return `${hnoteStore().blobs.url(rel)}?v=${encodeURIComponent(version)}`
}

// Bumping this runs every migration whose index is >= the stored user_version.
// Identical to the Expo app's list, so its hnotes.db opens as-is. user_version
// is a cursor, not proof of shape: a device that ran a build from a branch
// whose list was ordered differently (the #73 branch shipped hnote_bookmarks
// as v4, before the layout column existed) stores a version that skips a step
// here, so SCHEMA_REPAIRS below re-checks the actual schema on every open.
export const MIGRATIONS: string[] = [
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
  // v4 — notebook layout: 'pages' (a stack of US-Letter pages) or 'infinite'
  // (one canvas that grows as you write). Fixed at creation; every existing
  // notebook is a 'pages' one. Mirrors server migration 0019_hnote_layout.
  `
  ALTER TABLE hnotes ADD COLUMN layout TEXT NOT NULL DEFAULT 'pages' CHECK (layout IN ('pages', 'infinite'));
  `,
  // v5: explicit bookmark edits are independent of the single-writer ink manifest.
  // IF NOT EXISTS: the #73 branch created this same table as its v4.
  `CREATE TABLE IF NOT EXISTS hnote_bookmarks (
    hnote_id TEXT PRIMARY KEY REFERENCES hnotes(id) ON DELETE CASCADE,
    value INTEGER NOT NULL,
    revision INTEGER NOT NULL DEFAULT 1
  );`,
]

/**
 * Shape checks run after the versioned migrations, each paired with the
 * idempotent statement that restores it. Only additive steps belong here
 * (ADD COLUMN with a default, CREATE TABLE IF NOT EXISTS): a repair must never
 * touch existing rows beyond giving them the column's default.
 */
const SCHEMA_REPAIRS: { missing: string; present: string; repair: string }[] = [
  {
    missing: 'hnotes.layout',
    present: "SELECT 1 AS ok FROM pragma_table_info('hnotes') WHERE name = 'layout'",
    repair: MIGRATIONS[3],
  },
  {
    missing: 'hnote_bookmarks',
    present: "SELECT 1 AS ok FROM sqlite_master WHERE type = 'table' AND name = 'hnote_bookmarks'",
    repair: MIGRATIONS[4],
  },
]

/**
 * Open-time setup: WAL, foreign keys (page/image cascades), pending migrations
 * (the loop leaves user_version at MIGRATIONS.length), then a schema repair
 * pass so a db whose user_version lies about its shape still ends up at the
 * current schema with every row intact. Throws on failure: each step is its
 * own transaction, so the db stays at the last fully applied version.
 */
export async function migrateHnotes(): Promise<void> {
  const { sql } = hnoteStore()
  await sql.execScript('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;')
  const version = (await sql.get<{ user_version: number }>('PRAGMA user_version'))?.user_version ?? 0
  for (let i = version; i < MIGRATIONS.length; i++) {
    const migration = MIGRATIONS[i]
    await sql.tx(async (tx) => {
      await tx.execScript(migration)
      await tx.execScript(`PRAGMA user_version = ${i + 1}`)
    })
  }
  await sql.tx(async (tx) => {
    for (const { missing, present, repair } of SCHEMA_REPAIRS) {
      if (await tx.get(present)) continue
      console.warn(`[hnotes] schema repair: ${missing} missing at user_version ${version}`)
      await tx.execScript(repair)
    }
  })
}

export async function getSyncState(key: string): Promise<string | null> {
  return (await hnoteStore().sql.get<{ value: string }>('SELECT value FROM sync_state WHERE key = ?', [key]))?.value ?? null
}

export async function setSyncState(key: string, value: string, sql = hnoteStore().sql as Pick<Sql, 'run'>): Promise<void> {
  await sql.run('INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', [key, value])
}
