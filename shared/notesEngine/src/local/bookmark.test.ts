// @vitest-environment node
// WAB-233 — "pin" is gone from the product; a note is BOOKMARKED. The client
// model says `isBookmarked` and writes take `is_bookmarked`, while the SQLite
// column and the server wire field keep their legacy `is_pinned`/`isPinned`
// names so no database migration or sync break is needed.
import { DatabaseSync } from 'node:sqlite'
import { afterEach, beforeEach, expect, test } from 'vitest'
import { configureSync, type BlobStore, type SqlAdapter } from './adapter'
import { migrate } from './schema'
import { createNote, getNote, listNotes, updateNote } from './repo'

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
afterEach(() => db.close())

const storedFlag = (id: string): number | undefined =>
  (db.prepare('SELECT is_pinned FROM notes WHERE id = ?').get(id) as { is_pinned: number } | undefined)?.is_pinned

test('a note is bookmarked through is_bookmarked and reads back as isBookmarked', async () => {
  const note = await createNote({ title: 'Atlas', content: 'Body' })
  expect(note.isBookmarked).toBe(false)
  expect(storedFlag(note.id)).toBe(0)

  const bookmarked = await updateNote(note.id, { is_bookmarked: true })
  expect(bookmarked?.isBookmarked).toBe(true)
  // Storage keeps its legacy column name — this is a vocabulary change only.
  expect(storedFlag(note.id)).toBe(1)

  expect((await updateNote(note.id, { is_bookmarked: false }))?.isBookmarked).toBe(false)
  expect(storedFlag(note.id)).toBe(0)
})

test('creating a bookmarked note keeps the flag, and bookmarks sort to the top', async () => {
  const plain = await createNote({ title: 'Plain' })
  const marked = await createNote({ title: 'Marked', is_bookmarked: true })
  expect(marked.isBookmarked).toBe(true)
  expect((await getNote(marked.id))?.isBookmarked).toBe(true)

  const listed = await listNotes()
  expect(listed[0].id).toBe(marked.id)
  expect(listed.map(n => n.isBookmarked)).toEqual([true, false])
  expect(listed.find(n => n.id === plain.id)?.isBookmarked).toBe(false)
})

test('an unrelated update leaves the bookmark alone', async () => {
  const note = await createNote({ title: 'Atlas', is_bookmarked: true })
  await updateNote(note.id, { content: 'Rewritten' })
  expect(await getNote(note.id)).toMatchObject({ content: 'Rewritten', isBookmarked: true })
})
