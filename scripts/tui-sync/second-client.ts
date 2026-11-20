// The second device of `npm run test:tui:sync`: the TypeScript sync engine the desktop and
// mobile apps run (shared/notesEngine), on node:sqlite and a directory of blobs, driven one
// invocation at a time by the Rust tests (`raven-net/tests/dev_stack.rs`,
// `raven-tui/tests/pty/roundtrip.rs`). Its state lives in <state-dir>, so an edit made in one
// invocation is still queued in the next.
//
//   node second-client.mjs <state-dir> '<json array of steps>'
//
// Steps: {op:"sync"} · {op:"create",title,content} · {op:"update",id,title?,content?,at?} ·
// {op:"delete",id} · {op:"restore",id} · {op:"attach",name,mime,base64}. `at` backdates the
// edit. It prints one JSON line: the notes, the trash, the files (with their cached bytes)
// and how many rows are still queued.
//
// It talks to SYNC_TEST_API_URL only, and refuses any address that is not on this machine.
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { authHeadersFor, setApiToken } from '../../shared/notesEngine/src/apiFetch'
import { configureSync, type BlobStore, type SqlAdapter } from '../../shared/notesEngine/src/local/adapter'
import { createFileFromBytes, createNote, deleteNote, listFiles, listNotes, listTrashedNotes, restoreNote, updateNote } from '../../shared/notesEngine/src/local/repo'
import { migrate } from '../../shared/notesEngine/src/local/schema'
import { pull } from '../../shared/notesEngine/src/sync/pull'
import { countPending, push } from '../../shared/notesEngine/src/sync/push'

type Step =
  | { op: 'sync' }
  | { op: 'create'; title: string; content: string }
  | { op: 'update'; id: string; title?: string; content?: string; at?: string }
  | { op: 'delete'; id: string }
  | { op: 'restore'; id: string }
  | { op: 'attach'; name: string; mime: string; base64: string }

const baseUrl = (process.env.SYNC_TEST_API_URL ?? '').replace(/\/+$/, '')
assert(baseUrl, 'SYNC_TEST_API_URL is not set')
assert(['127.0.0.1', 'localhost', '[::1]'].includes(new URL(baseUrl).hostname), `not a local API: ${baseUrl}`)
setApiToken(process.env.SYNC_TEST_API_TOKEN ?? '')

const [stateDir, stepsJson] = process.argv.slice(2)
assert(stateDir && stepsJson, 'usage: second-client <state-dir> <steps json>')
mkdirSync(join(stateDir, 'blobs'), { recursive: true })
const db = new DatabaseSync(join(stateDir, 'second-client.db'))
const blobPath = (rel: string) => join(stateDir, 'blobs', rel)

const sql: SqlAdapter = {
  all: async (s, p = []) => db.prepare(s).all(...p) as never,
  get: async (s, p = []) => db.prepare(s).get(...p) as never,
  run: async (s, p = []) => { db.prepare(s).run(...p) },
  execScript: async s => db.exec(s),
  batch: async ops => {
    db.exec('BEGIN')
    try { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])); db.exec('COMMIT') } catch (error) { db.exec('ROLLBACK'); throw error }
  },
}
const blobs: BlobStore = {
  has: async rel => existsSync(blobPath(rel)),
  writeBytes: async (rel, data) => { mkdirSync(dirname(blobPath(rel)), { recursive: true }); writeFileSync(blobPath(rel), data) },
  readBytes: async rel => (existsSync(blobPath(rel)) ? new Uint8Array(readFileSync(blobPath(rel))) : null),
  localUri: rel => 'file://' + blobPath(rel),
  remove: async rel => { rmSync(blobPath(rel), { force: true }) },
  // The token rides on requests to the API only, as the apps' bridges send it.
  downloadFromUrl: async (url, rel) => {
    const response = await fetch(url, { headers: authHeadersFor(url, baseUrl) })
    if (!response.ok) throw new Error(`blob download failed (${response.status}): ${url}`)
    await blobs.writeBytes(rel, new Uint8Array(await response.arrayBuffer()))
  },
  uploadTo: async (url, rel, mime) => {
    const response = await fetch(url, { method: 'PUT', body: readFileSync(blobPath(rel)) as BodyInit, headers: { 'Content-Type': mime, ...authHeadersFor(url, baseUrl) } })
    if (!response.ok) throw new Error(`blob upload failed (${response.status}): ${url}`)
  },
}

function cachedBytes(id: string): string | null {
  const dir = blobPath(join('files', id))
  if (!existsSync(dir)) return null
  const original = readdirSync(dir).find(name => name.startsWith('original.'))
  return original ? readFileSync(join(dir, original)).toString('base64') : null
}

try {
  configureSync({ sql, blobs, baseUrl, randomUUID: () => crypto.randomUUID() })
  await migrate(sql)
  const created: string[] = []
  for (const step of JSON.parse(stepsJson) as Step[]) {
    switch (step.op) {
      case 'sync': await push(); await pull(); break
      case 'create': created.push((await createNote({ title: step.title, content: step.content })).id); break
      case 'update': {
        assert(await updateNote(step.id, { title: step.title, content: step.content }), `no note ${step.id}`)
        if (step.at) await sql.run('UPDATE notes SET updated_at = ? WHERE id = ?', [step.at, step.id])
        break
      }
      case 'delete': await deleteNote(step.id); break
      case 'restore': await restoreNote(step.id); break
      case 'attach': created.push((await createFileFromBytes(step.name, step.mime, new Uint8Array(Buffer.from(step.base64, 'base64')))).id); break
      default: throw new Error(`unknown step ${JSON.stringify(step)}`)
    }
  }
  const brief = (n: { id: string; title: string; content: string }) => ({ id: n.id, title: n.title, content: n.content })
  const files = (await listFiles()).map(f => ({ id: f.id, name: f.name, base64: cachedBytes(f.id) }))
  console.log(JSON.stringify({ created, notes: (await listNotes()).map(brief), trash: (await listTrashedNotes()).map(brief), files, pending: await countPending() }))
} finally {
  db.close()
}
