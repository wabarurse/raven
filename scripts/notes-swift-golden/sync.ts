// shared/notesEngine/src/local/repo.ts + sync/{push,pull,scheduler,statusStore}.ts, run for real
// over node:sqlite against a scripted server: which requests go out (in order, with their
// bodies), and which rows, cursor, cached blobs and status are left behind. The Swift app's
// SyncEngine / NotesRepo (mobile/notes/ravenNotes) replay the same cases and must match exactly.
//
// A case is a starting store plus steps. Steps are local writes (the repo, or raw SQL for a state
// the repo cannot produce) and sync runs with the replies the server gives, in order. A reply may
// carry `during`: SQL run the moment the request arrives, which is how "the user typed while the
// request was in flight" is written down. Time is fixed per case and ids are counted, so every
// stamp and id in the output is reproducible on both sides.
import { DatabaseSync } from 'node:sqlite'
import { isApiTokenRejected, setApiToken } from '../../shared/notesEngine/src/apiFetch'
import { configureSync, type BlobStore, type SqlAdapter } from '../../shared/notesEngine/src/local/adapter'
import { MIGRATIONS } from '../../shared/notesEngine/src/local/schema'
import { createFileFromBytes, createNote, deleteFile, deleteNote, hardDeleteNote, renameFile, restoreNote, updateNote } from '../../shared/notesEngine/src/local/repo'
import { pull } from '../../shared/notesEngine/src/sync/pull'
import { countPending, push } from '../../shared/notesEngine/src/sync/push'
import { syncNow } from '../../shared/notesEngine/src/sync/scheduler'
import { getSyncError, getSyncProgress, getSyncStatus, setSyncStatus } from '../../shared/notesEngine/src/sync/statusStore'

type Value = string | number | null
type Sql = { sql: string; params?: Value[] }
type Reply = { status?: number; data?: Record<string, unknown>; body?: unknown; network?: boolean; during?: Sql[] }
type BlobFailure = { match: string; status: number }
type Step =
  | { op: 'create'; title?: string; content?: string; bookmarked?: boolean }
  | { op: 'update'; id: string; content?: string; bookmarked?: boolean; public?: boolean }
  | { op: 'delete' | 'restore' | 'hardDelete' | 'deleteFile'; id: string }
  | { op: 'createFile'; name: string; mime: string; text: string }
  | { op: 'renameFile'; id: string; name: string }
  | ({ op: 'sql' } & Sql)
  | { op: 'push' | 'pull' | 'sync'; replies?: Reply[]; blobFail?: BlobFailure[] }
type Case = {
  name: string
  notes?: Record<string, Value>[]
  files?: Record<string, Value>[]
  syncState?: Record<string, Value>[]
  blobs?: string[]
  steps: Step[]
}

export const SYNC_BASE = 'http://127.0.0.1:9'
/** Each case starts its clock an hour after the last, so the engine's "never the same stamp twice" counter starts clean. */
export const SYNC_CLOCK = { start: Date.UTC(2026, 10, 21, 12), step: 3_600_000 }
export const syncUuid = (n: number): string => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`

function insertRows(db: DatabaseSync, table: string, rows: Record<string, Value>[]): void {
  for (const row of rows) {
    const columns = Object.keys(row)
    db.prepare(`INSERT INTO ${table} (${columns.join(', ')}) VALUES (${columns.map(() => '?').join(', ')})`).run(...Object.values(row))
  }
}

export async function sync(cases: Case[]): Promise<unknown> {
  const realNow = Date.now
  const realFetch = globalThis.fetch
  const realWarn = console.warn
  const realInfo = console.info
  const out = []
  setApiToken('')
  console.warn = () => {}
  console.info = () => {}
  try {
    for (const [number, input] of cases.entries()) {
      const clock = SYNC_CLOCK.start + number * SYNC_CLOCK.step
      Date.now = () => clock
      const db = new DatabaseSync(':memory:')
      MIGRATIONS.forEach((migration, i) => db.exec(`${migration}; PRAGMA user_version = ${i + 1}`))
      insertRows(db, 'notes', input.notes ?? [])
      insertRows(db, 'files', input.files ?? [])
      insertRows(db, 'sync_state', input.syncState ?? [])

      const sql: SqlAdapter = {
        all: async (query, args = []) => db.prepare(query).all(...args) as never,
        get: async (query, args = []) => db.prepare(query).get(...args) as never,
        run: async (query, args = []) => { db.prepare(query).run(...args) },
        execScript: async query => { db.exec(query) },
        batch: async ops => {
          db.exec('BEGIN')
          try {
            for (const op of ops) db.prepare(op.sql).run(...(op.params ?? []))
            db.exec('COMMIT')
          } catch (error) {
            db.exec('ROLLBACK')
            throw error
          }
        },
      }

      let requests: unknown[] = []
      let replies: Reply[] = []
      let blobFail: BlobFailure[] = []
      const present = new Set(input.blobs ?? [])
      const failing = (url: string) => blobFail.find(failure => url.includes(failure.match))
      const blobs: BlobStore = {
        has: async rel => present.has(rel),
        downloadFromUrl: async (url, rel) => {
          requests.push({ method: 'GET', url, rel })
          const failure = failing(url)
          if (failure) throw new Error(`blob download failed (${failure.status}): ${url}`)
          present.add(rel)
        },
        writeBytes: async rel => { present.add(rel) },
        readBytes: async () => null,
        uploadTo: async (url, rel, contentType) => {
          requests.push({ method: 'PUT', url, rel, contentType })
          const failure = failing(url)
          if (failure) throw new Error(`blob upload failed (${failure.status}): ${url}`)
        },
        localUri: rel => `file:///${rel}`,
        remove: async rel => { present.delete(rel) },
      }
      let ids = 0
      configureSync({ sql, blobs, baseUrl: SYNC_BASE, randomUUID: () => syncUuid(++ids) })

      globalThis.fetch = (async (url: string, init?: RequestInit) => {
        const body = typeof init?.body === 'string' ? JSON.parse(init.body) : null
        requests.push({ method: init?.method ?? 'GET', url, body })
        const reply = replies.shift()
        if (!reply) throw new Error(`case "${input.name}": no reply scripted for ${url}`)
        for (const edit of reply.during ?? []) db.prepare(edit.sql).run(...(edit.params ?? []))
        if (reply.network) throw new TypeError('Load failed')
        const status = reply.status ?? 200
        if (status < 200 || status >= 300) {
          const text = reply.body === undefined ? '' : JSON.stringify(reply.body)
          return { ok: false, status, statusText: '', text: async () => text, json: async () => JSON.parse(text) }
        }
        const data = { ...(reply.data ?? {}) }
        // "$echo": the server took every row exactly as sent (its canonical rows are the request's).
        if (data.notes === '$echo') data.notes = body.notes
        return { ok: true, status, statusText: '', text: async () => JSON.stringify({ data }), json: async () => ({ data }) }
      }) as never

      // The status store is module state: start every case from the engine's initial "pending".
      setSyncStatus('idle')
      setSyncStatus('pending')

      const steps = []
      for (const step of input.steps) {
        requests = []
        if (step.op === 'push' || step.op === 'pull' || step.op === 'sync') {
          replies = [...(step.replies ?? [])]
          blobFail = step.blobFail ?? []
          let result: unknown = null
          let error: string | null = null
          try {
            if (step.op === 'sync') await syncNow()
            else result = await (step.op === 'push' ? push() : pull())
          } catch (thrown) {
            error = isApiTokenRejected(thrown) ? 'token' : 'other'
          }
          if (replies.length) throw new Error(`case "${input.name}": ${replies.length} scripted repl${replies.length === 1 ? 'y was' : 'ies were'} never requested`)
          steps.push({
            op: step.op, result, error, requests,
            status: getSyncStatus(), errorKind: getSyncError(), progress: getSyncProgress(), pending: await countPending(),
          })
          continue
        }
        let result: unknown = null
        if (step.op === 'create') result = (await createNote({ title: step.title, content: step.content, is_bookmarked: step.bookmarked })).id
        else if (step.op === 'update') await updateNote(step.id, { content: step.content, is_bookmarked: step.bookmarked, is_public: step.public })
        else if (step.op === 'delete') await deleteNote(step.id)
        else if (step.op === 'restore') await restoreNote(step.id)
        else if (step.op === 'hardDelete') await hardDeleteNote(step.id)
        else if (step.op === 'createFile') result = (await createFileFromBytes(step.name, step.mime, new TextEncoder().encode(step.text))).id
        else if (step.op === 'renameFile') {
          try { await renameFile(step.id, step.name) } catch (thrown) { result = (thrown as Error).message }
        } else if (step.op === 'deleteFile') await deleteFile(step.id)
        else db.prepare(step.sql).run(...(step.params ?? []))
        steps.push({ op: step.op, result })
      }

      out.push({
        name: input.name,
        steps,
        notes: db.prepare('SELECT * FROM notes ORDER BY id').all(),
        files: db.prepare('SELECT * FROM files ORDER BY id').all(),
        syncState: db.prepare('SELECT * FROM sync_state ORDER BY key').all(),
        blobs: [...present].sort(),
      })
      db.close()
    }
  } finally {
    Date.now = realNow
    globalThis.fetch = realFetch
    console.warn = realWarn
    console.info = realInfo
  }
  return out
}
