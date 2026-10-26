// @vitest-environment node
import { DatabaseSync } from 'node:sqlite'
import { beforeEach, afterEach, expect, test, vi } from 'vitest'
import { configureSync, type BlobStore, type SqlAdapter } from '../local/adapter'
import { migrate } from '../local/schema'
import { createNote, getNote, updateNote } from '../local/repo'
import { push, countPending } from './push'
import { pull } from './pull'
import { syncNow } from './scheduler'
import { getSyncStatus } from './statusStore'

let db: DatabaseSync, sql: SqlAdapter
beforeEach(async () => {
  db = new DatabaseSync(':memory:')
  sql = {
    all: async (s, p = []) => db.prepare(s).all(...p) as never, get: async (s, p = []) => db.prepare(s).get(...p) as never,
    run: async (s, p = []) => { db.prepare(s).run(...p) }, execScript: async s => db.exec(s),
    batch: async ops => { db.exec('BEGIN'); try { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])); db.exec('COMMIT') } catch (error) { db.exec('ROLLBACK'); throw error } },
  }
  configureSync({ sql, blobs: {} as BlobStore, baseUrl: 'http://sync-test', randomUUID: () => crypto.randomUUID() })
  await migrate(sql)
})
afterEach(() => { db.close(); vi.restoreAllMocks(); vi.unstubAllGlobals() })
const response = (data: unknown) => ({ ok: true, json: async () => ({ data }) })

test('an edit made while a push is in flight remains dirty and is not replaced by the acknowledgement', async () => {
  const note = await createNote({ title: 'A', content: 'First' })
  vi.stubGlobal('fetch', vi.fn(async (_url, request) => {
    const snapshot = JSON.parse(request.body).notes[0]
    await updateNote(note.id, { content: 'Typed during upload' })
    return response({ applied: { notes: 1, files: 0 }, notes: [snapshot] })
  }))
  await push()
  expect((await getNote(note.id))?.content).toBe('Typed during upload')
  expect(await countPending()).toBe(1)
})

test('a local edit arriving between pull reads and its batch cannot be overwritten or skipped by the cursor', async () => {
  const note = await createNote({ title: 'A', content: 'Original' })
  await sql.run('UPDATE notes SET dirty = 0 WHERE id = ?', [note.id])
  const runBatch = sql.batch
  vi.spyOn(sql, 'batch').mockImplementationOnce(async ops => {
    await sql.run('UPDATE notes SET content = ?, dirty = 1 WHERE id = ?', ['Local edit', note.id])
    await runBatch(ops)
  })
  vi.stubGlobal('fetch', vi.fn(async () => response({ cursor: '9', notes: [{ ...note, content: 'Remote edit', isDeleted: false }], files: [] })))
  await pull()
  expect((await getNote(note.id))?.content).toBe('Local edit')
  expect(await sql.get('SELECT value FROM sync_state WHERE key = ?', ['revision_cursor'])).toBeUndefined()
})

test('failed sync keeps local changes and exposes an error until a successful retry', async () => {
  await createNote({ title: 'Offline', content: 'Keep me' })
  vi.spyOn(console, 'warn').mockImplementation(() => {})
  vi.stubGlobal('fetch', vi.fn(async () => { throw new Error('offline') }))
  await syncNow()
  expect(getSyncStatus()).toBe('error')
  expect(await countPending()).toBe(1)
  vi.stubGlobal('fetch', vi.fn(async (url, request) => String(url).endsWith('/push')
    ? response({ applied: { notes: 1, files: 0 }, notes: JSON.parse(request.body).notes })
    : response({ cursor: '1', notes: [], files: [] })))
  await syncNow()
  expect(getSyncStatus()).toBe('idle')
  expect(await countPending()).toBe(0)
})

test('a missing attachment leaves its metadata and blob queued instead of claiming successful upload', async () => {
  await sql.run("INSERT INTO files(id,name,ext,mime_type,size_bytes,created_at,updated_at,dirty,blob_dirty) VALUES ('missing','photo.png','png','image/png',12,'2026','2026',1,1)")
  configureSync({ sql, blobs: { has: async () => false } as unknown as BlobStore, baseUrl: 'http://sync-test', randomUUID: () => crypto.randomUUID() })
  const fetch = vi.fn(); vi.stubGlobal('fetch', fetch)
  await expect(push()).rejects.toThrow('missing from local storage')
  expect(fetch).not.toHaveBeenCalled()
  expect(await countPending()).toBe(1)
})

// WAB-226: typing while an upload is in flight left base_updated_at at the
// pulled revision, so the next push looked like a concurrent edit and the
// server preserved this device's own earlier text as a "(conflict copy …)".
test('an edit typed while an accepted push is in flight advances its base to the acknowledged revision', async () => {
  const pulled = '2026-09-15T04:00:00.000Z'
  const desktopNote = { id: 'desk', title: 'places in nyc to visit', content: 'Original', isPinned: false, isDeleted: false, createdAt: pulled, updatedAt: pulled }
  vi.stubGlobal('fetch', vi.fn(async () => response({ cursor: '1', notes: [desktopNote], files: [] })))
  await pull()
  await updateNote('desk', { content: 'First phone edit' })
  const pushes: { updatedAt: string; baseUpdatedAt: string | null }[] = []
  vi.stubGlobal('fetch', vi.fn(async (_url, request) => {
    const notes = JSON.parse(request.body).notes
    pushes.push(notes[0])
    if (pushes.length === 1) await updateNote('desk', { content: 'Typed during upload' })
    return response({ applied: { notes: 1, files: 0 }, notes }) // the server applied the row verbatim
  }))
  await push()
  expect(pushes[0].baseUpdatedAt).toBe(pulled)
  expect(await countPending()).toBe(1)
  await push()
  expect(pushes[1].baseUpdatedAt).toBe(pushes[0].updatedAt)
  expect((await getNote('desk'))?.content).toBe('Typed during upload')
  expect(await countPending()).toBe(0)
})

test('an edit typed while a rejected push is in flight keeps its base so the server preserves the competing text', async () => {
  const pulled = '2026-09-15T04:00:00.000Z'
  vi.stubGlobal('fetch', vi.fn(async () => response({ cursor: '1', notes: [{ id: 'desk', title: 'A', content: 'Original', isPinned: false, isDeleted: false, createdAt: pulled, updatedAt: pulled }], files: [] })))
  await pull()
  await updateNote('desk', { content: 'Phone edit' })
  const pushes: { baseUpdatedAt: string | null }[] = []
  vi.stubGlobal('fetch', vi.fn(async (_url, request) => {
    const note = JSON.parse(request.body).notes[0]
    pushes.push(note)
    if (pushes.length === 1) await updateNote('desk', { content: 'Typed during upload' })
    return response({ applied: { notes: 0, files: 0 }, notes: [{ ...note, content: 'Newer desktop text', updatedAt: '2030-01-01T00:00:00.000Z' }] })
  }))
  await push()
  expect((await getNote('desk'))?.content).toBe('Typed during upload')
  await push()
  expect(pushes[1].baseUpdatedAt).toBe(pulled)
})
