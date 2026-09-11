// @vitest-environment node
import { DatabaseSync } from 'node:sqlite'
import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { backfillTitlesSql } from '@notes-engine'
import { createHnote, updateHnote } from './repo'

const state = vi.hoisted(() => ({ db: null as unknown as DatabaseSync }))
vi.mock('./db', () => ({ getDb: () => ({
  runSync: (q: string, ...args: (string | number | null)[]) => state.db.prepare(q).run(...args),
  getFirstSync: (q: string, ...args: (string | number | null)[]) => state.db.prepare(q).get(...args),
  getAllSync: (q: string, ...args: (string | number | null)[]) => state.db.prepare(q).all(...args),
}) }))
vi.mock('./uuid', () => ({ randomUUID: () => crypto.randomUUID() }))
vi.mock('./blobStore', () => ({}))
beforeEach(() => {
  state.db = new DatabaseSync(':memory:')
  state.db.exec('CREATE TABLE hnotes (id TEXT PRIMARY KEY, title TEXT, is_pinned INTEGER, preview_path TEXT, created_at TEXT, updated_at TEXT, dirty INTEGER)')
})
afterEach(() => state.db.close())

test('persists numbered Hnote defaults and keeps user titles during unrelated changes', () => {
  expect(createHnote({}).title).toBe('new hnote (1)')
  expect(createHnote({ title: '  ' }).title).toBe('new hnote (2)')
  const named = createHnote({ title: 'Sketches' })
  expect(updateHnote(named.id, { is_pinned: true })?.title).toBe('Sketches')
  expect(updateHnote(named.id, { title: null })?.title).toBe('new hnote (3)')
})

test('backfills old unnamed Hnotes without overwriting names or colliding with existing defaults', () => {
  state.db.exec("INSERT INTO hnotes (id, title, created_at) VALUES ('named', 'Sketches', '2020'), ('reserved', 'new hnote (1)', '2020'), ('blank', '  ', '2021'), ('null', NULL, '2022')")
  state.db.exec(backfillTitlesSql('hnote'))
  const titles = state.db.prepare('SELECT title FROM hnotes ORDER BY created_at, id').all().map(row => row.title)
  expect(titles).toEqual(['Sketches', 'new hnote (1)', 'new hnote (2)', 'new hnote (3)'])
  state.db.exec(backfillTitlesSql('hnote'))
  expect(state.db.prepare('SELECT title FROM hnotes ORDER BY created_at, id').all().map(row => row.title)).toEqual(titles)
})
