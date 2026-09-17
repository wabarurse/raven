// @vitest-environment node
import { DatabaseSync } from 'node:sqlite'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { configureSync, type SqlAdapter, type BlobStore } from './adapter'
import { migrate, MIGRATIONS } from './schema'
import { createNote, updateNote, getNote, deleteNote } from './repo'
import { push } from '../sync/push'
import { pull } from '../sync/pull'

let db: DatabaseSync
let sql: SqlAdapter
beforeEach(async () => {
  db = new DatabaseSync(':memory:')
  sql = {
    all: async (query, args = []) => db.prepare(query).all(...args) as never,
    get: async (query, args = []) => db.prepare(query).get(...args) as never,
    run: async (query, args = []) => { db.prepare(query).run(...args) },
    execScript: async query => { db.exec(query) },
    batch: async ops => { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])) },
  }
  configureSync({ sql, blobs: {} as BlobStore, baseUrl: 'http://test', randomUUID: () => crypto.randomUUID() })
  await migrate(sql)
})
afterEach(() => { db.close(); vi.unstubAllGlobals() })

test('stores independent titles, numbers unnamed notes atomically, and preserves titles across edits and trash', async () => {
  const [a, b] = await Promise.all([createNote({ content: 'Body A' }), createNote({ content: 'Body B' })])
  expect([a.title, b.title]).toEqual(['new note (1)', 'new note (2)'])
  const named = await createNote({ title: 'Project Atlas', content: '# Different body' })
  expect(named.title).toBe('Project Atlas')
  await updateNote(named.id, { content: 'Changed body', is_bookmarked: true })
  expect(await getNote(named.id)).toMatchObject({ title: 'Project Atlas', content: 'Changed body', isBookmarked: true })
  await updateNote(named.id, { title: 'Renamed' })
  expect(await getNote(named.id)).toMatchObject({ title: 'Renamed', content: 'Changed body' })
  await deleteNote(b.id)
  expect((await createNote({ title: ' \t ' })).title).toBe('new note (3)')
  await updateNote(named.id, { title: '' })
  expect((await getNote(named.id))?.title).toBe('new note (4)')
})

test('upgrades old SQLite notes once without rewriting content or losing dirty edits', async () => {
  db.close()
  db = new DatabaseSync(':memory:')
  db.exec(MIGRATIONS[0])
  db.exec("PRAGMA user_version = 1; INSERT INTO notes (id, content, created_at, updated_at, dirty) VALUES ('old', '# Old body', '2020', '2020', 1)")
  await migrate(sql)
  const old = await getNote('old')
  expect(old).toMatchObject({ title: 'new note (1)', content: '# Old body' })
  await migrate(sql)
  expect(await getNote('old')).toEqual(old)
  expect(db.prepare('SELECT dirty FROM notes').get()?.dirty).toBe(1)
})

test('push/pull round-trips titles and protects a pending local rename', async () => {
  const note = await createNote({ title: 'Local title', content: 'Separate body' })
  const fetch = vi.fn().mockResolvedValue({ ok: true, json: async () => ({ data: { applied: { notes: 1, files: 0 } } }) })
  vi.stubGlobal('fetch', fetch)
  await push()
  expect(JSON.parse(fetch.mock.calls[0][1].body).notes[0]).toMatchObject({ title: 'Local title', content: 'Separate body' })
  const remote = { ...note, title: 'Remote title', isDeleted: false }
  fetch.mockResolvedValue({ ok: true, json: async () => ({ data: { serverTime: '2026', notes: [remote], files: [] } }) })
  await pull()
  expect((await getNote(note.id))?.title).toBe('Remote title')
  await updateNote(note.id, { title: 'Pending rename' })
  await pull()
  expect((await getNote(note.id))?.title).toBe('Pending rename')
})
