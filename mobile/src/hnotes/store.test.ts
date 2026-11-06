// @vitest-environment node
// The handwritten-notes store and sync against real SQLite (node:sqlite) and a
// temp blob directory — the same SQL the device runs through TwozeroNative.
import { DatabaseSync } from 'node:sqlite'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { backfillTitlesSql } from '@notes-engine/local/titles'
import type { SqlAdapter, SqlParam } from '@notes-engine/local/adapter'
import { serialSql } from '@mobile/lib/sql'
import { MIGRATIONS, configureHnoteStore, hnoteStore, migrateHnotes } from './store'
import * as repo from './repo'
import { countPendingChanges, hydrate, isHydrated, lastPushAt, push } from './sync'

let dir: string
let db: DatabaseSync
const uploads: { url: string; rel: string; bytes: string }[] = []
const downloads: { url: string; rel: string }[] = []

function nodeSql(database: DatabaseSync): SqlAdapter {
  const bind = (params: SqlParam[] = []) => params.map((p) => (typeof p === 'number' && Number.isInteger(p) ? BigInt(p) : p))
  const rows = (sql: string, params?: SqlParam[]) => {
    const stmt = database.prepare(sql)
    if (!stmt.columns().length) { stmt.run(...bind(params)); return [] }
    return (stmt.all(...bind(params)) as Record<string, unknown>[]).map((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, typeof v === 'bigint' ? Number(v) : v])))
  }
  return {
    all: async (sql, params) => rows(sql, params) as never,
    get: async (sql, params) => rows(sql, params)[0] as never,
    run: async (sql, params) => { rows(sql, params) },
    batch: async (ops) => { database.exec('BEGIN'); try { for (const o of ops) rows(o.sql, o.params); database.exec('COMMIT') } catch (e) { database.exec('ROLLBACK'); throw e } },
    execScript: async (sql) => { database.exec(sql) },
  }
}

const root = () => join(dir, 'Documents')
const abs = (rel: string) => join(root(), rel)
const fromUrl = (url: string) => fileURLToPath(url.split('?')[0])
const ensure = (path: string) => mkdirSync(dirname(path), { recursive: true })

beforeEach(async () => {
  dir = mkdtempSync(join(tmpdir(), 'raven-hnotes-'))
  db = new DatabaseSync(join(dir, 'hnotes.db'))
  uploads.length = 0
  downloads.length = 0
  configureHnoteStore({
    sql: serialSql(nodeSql(db)),
    randomUUID: () => crypto.randomUUID(),
    blobs: {
      url: (rel) => pathToFileURL(abs(rel)).href,
      importFile: async (from, rel, copy) => { ensure(abs(rel)); (copy ? copyFileSync : renameSync)(fromUrl(from), abs(rel)) },
      remove: async (rel) => rmSync(abs(rel), { recursive: true, force: true }),
      rename: async (from, to) => { if (!existsSync(abs(from))) return; ensure(abs(to)); rmSync(abs(to), { recursive: true, force: true }); renameSync(abs(from), abs(to)) },
      copy: async (from, to) => { if (!existsSync(abs(from))) return false; ensure(abs(to)); copyFileSync(abs(from), abs(to)); return true },
      download: async (url, rel) => { downloads.push({ url, rel }); ensure(abs(rel)); writeFileSync(abs(rel), 'downloaded ' + url) },
      upload: async (url, rel) => { if (existsSync(abs(rel))) uploads.push({ url, rel, bytes: readFileSync(abs(rel), 'utf8') }) },
    },
  })
  await migrateHnotes()
})

afterEach(() => {
  vi.unstubAllGlobals()
  db.close()
  rmSync(dir, { recursive: true, force: true })
})

/** A temp export like the native canvas writes, as a file:// URL. */
function tempFile(name: string, body: string): string {
  const path = join(dir, 'tmp', name)
  ensure(path)
  writeFileSync(path, body)
  return pathToFileURL(path).href
}

test('migrations reach v5 and are idempotent, so an Expo-era hnotes.db opens as-is', async () => {
  expect(db.prepare('PRAGMA user_version').get()).toEqual({ user_version: 5 })
  await migrateHnotes()
  expect(db.prepare('PRAGMA user_version').get()).toEqual({ user_version: 5 })
  expect(db.prepare("SELECT name FROM pragma_table_info('hnote_pages') WHERE name = 'template'").get()).toBeTruthy()
  expect(db.prepare("SELECT dflt_value FROM pragma_table_info('hnotes') WHERE name = 'layout'").get()).toEqual({ dflt_value: "'pages'" })
})

/** Swap the store onto a second, un-migrated db file shaped by `setup`, then migrate it. */
async function migrateLegacyDb(setup: (legacy: DatabaseSync) => void): Promise<DatabaseSync> {
  db.close()
  db = new DatabaseSync(join(dir, 'legacy.db'))
  setup(db)
  configureHnoteStore({ ...hnoteStore(), sql: serialSql(nodeSql(db)) })
  await migrateHnotes()
  return db
}
const schemaOf = (database: DatabaseSync) => database.prepare("SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY type, name").all()
const seedHnote = (database: DatabaseSync) => database.exec("INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES ('kept', 'Sketches', 1, '2020', '2020', 0)")

test('a v3 (pre-layout, pre-bookmarks) db migrates to v5 with its rows intact', async () => {
  const legacy = await migrateLegacyDb((d) => { for (const m of MIGRATIONS.slice(0, 3)) d.exec(m); d.exec('PRAGMA user_version = 3'); seedHnote(d) })
  expect(legacy.prepare('PRAGMA user_version').get()).toEqual({ user_version: 5 })
  expect(legacy.prepare("SELECT id, title, is_pinned, dirty, layout FROM hnotes").all()).toEqual([{ id: 'kept', title: 'Sketches', is_pinned: 1, dirty: 0, layout: 'pages' }])
  expect(legacy.prepare("SELECT name FROM sqlite_master WHERE name = 'hnote_bookmarks'").get()).toBeTruthy()
  expect(schemaOf(legacy)).toEqual(schemaOf(new DatabaseSync(join(dir, 'hnotes.db')))) // same shape as a fresh install
})

test('self-heals a #73-shaped v4 db (bookmarks table present, no layout column) without losing rows', async () => {
  // What a phone that ran the feat/hnotes-core-polish build has on disk: its v4 was the bookmarks table.
  const legacy = await migrateLegacyDb((d) => {
    for (const m of MIGRATIONS.slice(0, 3)) d.exec(m)
    d.exec('CREATE TABLE hnote_bookmarks (hnote_id TEXT PRIMARY KEY REFERENCES hnotes(id) ON DELETE CASCADE, value INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 1)')
    d.exec('PRAGMA user_version = 4')
    seedHnote(d)
    d.exec("INSERT INTO hnote_bookmarks (hnote_id, value, revision) VALUES ('kept', 3, 2)")
  })
  expect(legacy.prepare('PRAGMA user_version').get()).toEqual({ user_version: 5 })
  expect(legacy.prepare("SELECT dflt_value FROM pragma_table_info('hnotes') WHERE name = 'layout'").get()).toEqual({ dflt_value: "'pages'" })
  expect(legacy.prepare('SELECT id, title, is_pinned, dirty, layout FROM hnotes').all()).toEqual([{ id: 'kept', title: 'Sketches', is_pinned: 1, dirty: 0, layout: 'pages' }])
  expect(legacy.prepare('SELECT * FROM hnote_bookmarks').all()).toEqual([{ hnote_id: 'kept', value: 3, revision: 2 }])
  // The failing insert from the bug report now works, and a repeat open is a no-op.
  const created = await repo.createHnote({ title: 'Endless', layout: 'infinite' })
  expect((await repo.getHnote(created.id))?.layout).toBe('infinite')
  const before = schemaOf(legacy)
  await migrateHnotes()
  expect(schemaOf(legacy)).toEqual(before)
  expect(legacy.prepare('PRAGMA user_version').get()).toEqual({ user_version: 5 })
  expect(legacy.prepare('SELECT count(*) AS n FROM hnotes').get()).toEqual({ n: 2 })
})

test('a failed migration step leaves the db at the last applied version and rethrows', async () => {
  // Pretend v3 ran but the layout step cannot apply: the ALTER hits a column that already exists under a different shape.
  await expect(migrateLegacyDb((d) => { for (const m of MIGRATIONS.slice(0, 3)) d.exec(m); d.exec('PRAGMA user_version = 3'); d.exec('ALTER TABLE hnotes ADD COLUMN layout BLOB') })).rejects.toThrow(/duplicate column/)
  expect(db.prepare('PRAGMA user_version').get()).toEqual({ user_version: 3 })
  expect(db.prepare("SELECT name FROM sqlite_master WHERE name = 'hnote_bookmarks'").get()).toBeUndefined()
})

test('layout is chosen at creation, defaults to pages, and no update can flip it', async () => {
  const paged = await repo.createHnote({ title: 'Paged' })
  const infinite = await repo.createHnote({ title: 'Endless', layout: 'infinite' })
  expect(paged.layout).toBe('pages')
  expect(infinite.layout).toBe('infinite')
  // updateHnote takes no layout; even a smuggled one must not reach the row.
  await repo.updateHnote(infinite.id, { title: 'Still endless', layout: 'pages' } as never)
  expect((await repo.getHnote(infinite.id))?.layout).toBe('infinite')
  expect(() => db.exec(`UPDATE hnotes SET layout = 'spiral' WHERE id = '${paged.id}'`)).toThrow(/CHECK/)
  // Pages never move into an infinite note: it stays one canvas.
  const page = await repo.createPage(paged.id)
  await expect(repo.movePages([page.id], infinite.id)).rejects.toThrow(/infinite/)
  expect((await repo.listPages(paged.id)).map((p) => p.id)).toEqual([page.id])
})

test('persists numbered Hnote defaults and keeps user titles during unrelated changes', async () => {
  expect((await repo.createHnote({})).title).toBe('new hnote (1)')
  expect((await repo.createHnote({ title: '  ' })).title).toBe('new hnote (2)')
  const named = await repo.createHnote({ title: 'Sketches' })
  expect((await repo.updateHnote(named.id, { is_pinned: true }))?.title).toBe('Sketches')
  expect((await repo.updateHnote(named.id, { title: null }))?.title).toBe('new hnote (3)')
  expect((await repo.listHnotes())[0].id).toBe(named.id) // pinned first
})

test('backfills old unnamed Hnotes without overwriting names or colliding with existing defaults', () => {
  db.exec("INSERT INTO hnotes (id, title, created_at, updated_at) VALUES ('named', 'Sketches', '2020', '2020'), ('reserved', 'new hnote (1)', '2020', '2020'), ('blank', '  ', '2021', '2021'), ('null', NULL, '2022', '2022')")
  db.exec(backfillTitlesSql('hnote'))
  const titles = () => db.prepare('SELECT title FROM hnotes ORDER BY created_at, id').all().map((row) => row.title)
  expect(titles()).toEqual(['Sketches', 'new hnote (1)', 'new hnote (2)', 'new hnote (3)'])
  db.exec(backfillTitlesSql('hnote'))
  expect(titles()).toEqual(['Sketches', 'new hnote (1)', 'new hnote (2)', 'new hnote (3)'])
})

test('pages insert, reorder, save drawings (moved into the store), keep the cover in step and tombstone deletes', async () => {
  const hnote = await repo.createHnote({ title: 'Doc' })
  const first = await repo.createPage(hnote.id, undefined, 'grid')
  const second = await repo.createPage(hnote.id)
  const inserted = await repo.createPage(hnote.id, 0)
  expect((await repo.listPages(hnote.id)).map((p) => p.id)).toEqual([inserted.id, first.id, second.id])
  expect(first.template).toBe('grid')

  const drawing = tempFile('d.bin', 'ink'), preview = tempFile('p.png', 'png')
  await repo.savePageDrawing(inserted.id, drawing, preview)
  expect(existsSync(fromUrl(drawing))).toBe(false) // moved, not copied
  const saved = (await repo.listPages(hnote.id))[0]
  expect(readFileSync(fromUrl(saved.drawingUrl!), 'utf8')).toBe('ink')
  expect(saved.previewUrl).toMatch(/preview\.png\?v=/)
  expect((await repo.getHnote(hnote.id))?.previewUrl).toMatch(new RegExp(`${inserted.id}/preview\\.png`))

  await repo.reorderPage(second.id, 0)
  expect((await repo.listPages(hnote.id)).map((p) => p.id)).toEqual([second.id, inserted.id, first.id])
  expect((await repo.getHnote(hnote.id))?.previewUrl).toBeNull() // page 0 has no preview now

  await repo.deletePage(inserted.id)
  expect((await repo.listPages(hnote.id)).map((p) => [p.id, p.position])).toEqual([[second.id, 0], [first.id, 1]])
  expect(existsSync(abs(`hnotes/${hnote.id}/pages/${inserted.id}`))).toBe(false)
  expect(db.prepare("SELECT entity, hnote_id FROM tombstones WHERE id = ?").get(inserted.id)).toEqual({ entity: 'page', hnote_id: hnote.id })
})

test('images, duplication and moving pages to another notebook carry their blobs', async () => {
  const a = await repo.createHnote({ title: 'A' }), b = await repo.createHnote({ title: 'B' })
  const page = await repo.createPage(a.id)
  await repo.savePageDrawing(page.id, tempFile('d', 'ink'), tempFile('p', 'png'))
  const image = await repo.addPageImage(page.id, tempFile('photo.png', 'photo'), { x: 0.1, y: 0.2, width: 0.4, height: 0.3 })
  expect(image && readFileSync(fromUrl(image.url), 'utf8')).toBe('photo')
  await repo.updatePageImage(image!.id, { rotation: 1.5 })

  await repo.duplicatePages(a.id, [page.id])
  const [original, copy] = await repo.listPages(a.id)
  expect(original.id).toBe(page.id)
  expect(copy.images).toHaveLength(1)
  expect(copy.images[0].rotation).toBe(1.5)
  expect(readFileSync(fromUrl(copy.drawingUrl!), 'utf8')).toBe('ink')

  await repo.movePages([copy.id], b.id)
  expect((await repo.listPages(a.id)).map((p) => p.id)).toEqual([page.id])
  const [moved] = await repo.listPages(b.id)
  expect(moved.id).toBe(copy.id)
  expect(fromUrl(moved.drawingUrl!)).toContain(`hnotes/${b.id}/pages/${copy.id}/drawing`)
  expect(readFileSync(fromUrl(moved.images[0].url), 'utf8')).toBe('photo')
  expect((await repo.getHnote(b.id))?.previewUrl).toContain(`hnotes/${b.id}/pages/${copy.id}/preview.png`)

  await repo.deletePageImage(image!.id)
  expect((await repo.listPages(a.id))[0].images).toEqual([])
  await repo.deleteHnote(a.id)
  expect(existsSync(abs(`hnotes/${a.id}`))).toBe(false)
  expect(db.prepare("SELECT COUNT(*) AS n FROM tombstones WHERE hnote_id = ?").get(a.id)).toEqual({ n: 0 })
  expect(db.prepare("SELECT entity FROM tombstones WHERE id = ?").get(a.id)).toEqual({ entity: 'hnote' })
})

test('a failed transaction rolls back every statement in it', async () => {
  const { sql } = hnoteStore()
  await expect(sql.tx(async (tx) => {
    await tx.run("INSERT INTO sync_state (key, value) VALUES ('a', '1')")
    throw new Error('boom')
  })).rejects.toThrow('boom')
  expect(await sql.get("SELECT value FROM sync_state WHERE key = 'a'")).toBeUndefined()
})

test('push uploads dirty blobs, then one full manifest, and clears only what it sent', async () => {
  const hnote = await repo.createHnote({ title: 'Doc' })
  const page = await repo.createPage(hnote.id)
  await repo.savePageDrawing(page.id, tempFile('d', 'ink'), tempFile('p', 'png'))
  const gone = await repo.createPage(hnote.id)
  await repo.deletePage(gone.id)
  const posted: { url: string; body: string }[] = []
  vi.stubGlobal('fetch', async (url: string, init: RequestInit) => {
    if (url.endsWith('/api/hnotes')) return new Response(JSON.stringify({ data: [] }))
    posted.push({ url, body: String(init.body) })
    return new Response(JSON.stringify({ data: { serverTime: '2026-09-19T00:00:00Z' } }), { status: 200 })
  })

  expect(await countPendingChanges()).toBeGreaterThan(0)
  expect(await push('http://api')).toEqual({ pushed: true, serverTime: '2026-09-19T00:00:00Z' })
  expect(uploads.map((u) => [u.url, u.bytes])).toEqual([
    [`http://api/api/hnotes/${hnote.id}/pages/${page.id}/blobs/drawing`, 'ink'],
    [`http://api/api/hnotes/${hnote.id}/pages/${page.id}/blobs/preview`, 'png'],
  ])
  expect(posted.map((p) => p.url)).toEqual(['http://api/api/hnotes/sync/push'])
  const manifest = JSON.parse(posted[0].body)
  expect(manifest.hnotes).toEqual([expect.objectContaining({ id: hnote.id, title: 'Doc', hasPreview: true, layout: 'pages' })])
  expect(manifest.pages).toEqual([expect.objectContaining({ id: page.id, position: 0, hasDrawing: true, template: 'blank' })])
  expect(manifest.deletes.pages).toEqual([{ id: gone.id, hnoteId: hnote.id }])
  expect(await countPendingChanges()).toBe(0)
  expect(await lastPushAt()).toBe('2026-09-19T00:00:00Z')
  expect(await push('http://api')).toEqual({ pushed: false, reason: 'nothing-dirty' })
})

test('hydrate imports the server snapshot once, blobs before rows, clean and skipping local ids', async () => {
  const local = await repo.createHnote({ title: 'Local wins' })
  const snapshot = {
    serverTime: 'now',
    hnotes: [
      { id: local.id, title: 'Server copy', isPinned: false, createdAt: '2020', updatedAt: '2020', pages: [] },
      { id: 'h0', title: 'Old server', isPinned: false, createdAt: '2019', updatedAt: '2019', pages: [] }, // pre-layout server: no field
      {
        id: 'h1', title: null, isPinned: true, layout: 'infinite', createdAt: '2021', updatedAt: '2021',
        pages: [{ id: 'p1', position: 0, drawingUrl: 'http://s/d', previewUrl: 'http://s/p', backgroundUrl: null, template: 'lined', createdAt: '2021', updatedAt: '2021',
          images: [{ id: 'i1', x: 0, y: 0, width: 0.5, height: 0.5, rotation: 0, url: 'http://s/i', createdAt: '2021', updatedAt: '2021' }] }],
      },
    ],
  }
  vi.stubGlobal('fetch', async () => new Response(JSON.stringify({ data: snapshot }), { status: 200 }))
  expect(await hydrate('http://api')).toBe(true)
  expect(await isHydrated()).toBe(true)
  expect(downloads.map((d) => d.rel)).toEqual(['hnotes/h1/pages/p1/drawing', 'hnotes/h1/pages/p1/preview.png', 'hnotes/h1/pages/p1/images/i1.png'])
  expect((await repo.getHnote(local.id))?.title).toBe('Local wins')
  const hydrated = await repo.getHnote('h1')
  expect(hydrated).toMatchObject({ title: 'new hnote (1)', isPinned: true, layout: 'infinite' })
  expect((await repo.getHnote('h0'))?.layout).toBe('pages')
  expect(hydrated?.previewUrl).toContain('hnotes/h1/pages/p1/preview.png')
  const [page] = await repo.listPages('h1')
  expect(page).toMatchObject({ template: 'lined', images: [expect.objectContaining({ id: 'i1' })] })
  expect(db.prepare("SELECT dirty, drawing_dirty FROM hnote_pages WHERE id = 'p1'").get()).toEqual({ dirty: 0, drawing_dirty: 0 })
  vi.stubGlobal('fetch', async () => { throw new Error('must not refetch') })
  expect(await hydrate('http://api')).toBe(true)
})


test('bookmarks pull from desktop, explicit offline edits win, and mid-flight edits stay pending', async () => {
  const hnote = await repo.createHnote({ title: 'Shared metadata' })
  const posted: boolean[] = []
  let remote = true
  let editDuringPatch = false
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    if (init?.method === 'PATCH') {
      const value = JSON.parse(String(init.body)).is_pinned as boolean
      posted.push(value); remote = value
      if (editDuringPatch) { editDuringPatch = false; await repo.updateHnote(hnote.id, { is_pinned: true }) }
      return new Response(JSON.stringify({ data: {} }))
    }
    return new Response(JSON.stringify({ data: url.endsWith('/api/hnotes') ? [{ id: hnote.id, isPinned: remote }] : { serverTime: 'now' } }))
  })
  await push('http://api')
  expect((await repo.getHnote(hnote.id))?.isPinned).toBe(true)
  await repo.updateHnote(hnote.id, { is_pinned: false })
  editDuringPatch = true
  await push('http://api')
  expect(posted).toEqual([false])
  expect((await repo.getHnote(hnote.id))?.isPinned).toBe(true)
  expect(await countPendingChanges()).toBeGreaterThan(0)
  await push('http://api')
  expect(posted).toEqual([false, true])
  expect(await countPendingChanges()).toBe(0)
})

test('deleted media can be restored by undo with its bytes and cleared tombstone', async () => {
  const hnote = await repo.createHnote({ title: 'Media' })
  const page = await repo.createPage(hnote.id)
  const image = (await repo.addPageImage(page.id, tempFile('image.png', 'pixels'), { x: 0.1, y: 0.2, width: 0.3, height: 0.4 }))!
  await repo.deletePageImage(image.id)
  await repo.restorePageImages(page.id, [image])
  const restored = (await repo.listPages(hnote.id))[0].images[0]
  expect(restored).toMatchObject({ id: image.id, x: image.x, y: image.y, width: image.width, height: image.height })
  expect(readFileSync(fromUrl(restored.url), 'utf8')).toBe('pixels')
  expect(db.prepare('SELECT * FROM tombstones WHERE id = ?').get(image.id)).toBeUndefined()
  expect(db.prepare('SELECT image_dirty FROM hnote_page_images WHERE id = ?').get(image.id)).toEqual({ image_dirty: 1 })
})
