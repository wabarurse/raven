// shared/notesEngine/src/local/repo.ts `updateNote` — a rename, run for real over node:sqlite:
// which rows change, to what text, with which stamps and dirty flags. The terminal app's store
// (`raven-store` `Store::update_note`) replays the same cases and must leave the same rows.
import { DatabaseSync } from 'node:sqlite'
import { configureSync, type BlobStore, type SqlAdapter } from '../../shared/notesEngine/src/local/adapter'
import { MIGRATIONS } from '../../shared/notesEngine/src/local/schema'
import { updateNote } from '../../shared/notesEngine/src/local/repo'

type Row = { id: string; title: string; content: string; deleted?: boolean }
type Step = { id: string; title?: string; content?: string }
type Case = { name: string; notes: Row[]; steps: Step[] }

/** Each case starts its clock an hour after the last, so the engine's "never the same stamp twice" counter starts clean. */
export const RENAME_CLOCK = { start: Date.UTC(2026, 10, 13, 12), step: 3_600_000 }

export async function rename(cases: Case[]): Promise<unknown> {
  const realNow = Date.now
  const out = []
  try {
    for (const [number, input] of cases.entries()) {
      const clock = RENAME_CLOCK.start + number * RENAME_CLOCK.step
      Date.now = () => clock
      const db = new DatabaseSync(':memory:')
      MIGRATIONS.forEach((migration, i) => db.exec(`${migration}; PRAGMA user_version = ${i + 1}`))
      const sql: SqlAdapter = {
        all: async (query, args = []) => db.prepare(query).all(...args) as never,
        get: async (query, args = []) => db.prepare(query).get(...args) as never,
        run: async (query, args = []) => { db.prepare(query).run(...args) },
        execScript: async query => { db.exec(query) },
        batch: async ops => { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])) },
      }
      configureSync({ sql, blobs: {} as BlobStore, baseUrl: 'http://127.0.0.1:9', randomUUID: () => { throw new Error('no ids are made here') } })
      const insert = db.prepare('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, ?, ?, ?, 0)')
      for (const [at, row] of input.notes.entries()) {
        const made = new Date(clock - 86_400_000 + at * 1000).toISOString()
        insert.run(row.id, row.title, row.content, row.deleted ? 1 : 0, made, made)
      }
      const steps = []
      for (const step of input.steps) {
        const body: { title?: string; content?: string } = {}
        if (step.title !== undefined) body.title = step.title
        if (step.content !== undefined) body.content = step.content
        const returned = await updateNote(step.id, body)
        steps.push({
          returned: returned ? { id: returned.id, title: returned.title, content: returned.content, updatedAt: returned.updatedAt } : null,
          rows: db.prepare('SELECT id, title, content, is_deleted, updated_at, dirty FROM notes ORDER BY id').all(),
        })
      }
      db.close()
      out.push({ name: input.name, clock, notes: input.notes, input: input.steps, steps })
    }
  } finally {
    Date.now = realNow
  }
  return { cases: out }
}
