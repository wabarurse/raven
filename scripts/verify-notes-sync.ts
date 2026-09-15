import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { configureSync, type BlobStore, type SqlAdapter } from '../shared/notesEngine/src/local/adapter'
import { migrate } from '../shared/notesEngine/src/local/schema'
import { createNote, updateNote, getNote, listNotes, deleteNote, restoreNote, createFileFromBytes } from '../shared/notesEngine/src/local/repo'
import { push, countPending } from '../shared/notesEngine/src/sync/push'
import { pull } from '../shared/notesEngine/src/sync/pull'

// Intentionally restricted to a disposable local API. Never seed real accounts.
const baseUrl = process.env.SYNC_TEST_API_URL ?? 'http://127.0.0.1:18464'
assert(['127.0.0.1', 'localhost'].includes(new URL(baseUrl).hostname), 'Use an isolated local API')
const token = 'Sync acceptance ' + crypto.randomUUID()
function client() {
  const db = new DatabaseSync(':memory:')
  const bytes = new Map<string, Uint8Array>()
  let failDownload = false
  const sql: SqlAdapter = {
    all: async (s, p = []) => db.prepare(s).all(...p) as never,
    get: async (s, p = []) => db.prepare(s).get(...p) as never,
    run: async (s, p = []) => { db.prepare(s).run(...p) }, execScript: async s => db.exec(s),
    batch: async ops => { db.exec('BEGIN'); try { for (const op of ops) db.prepare(op.sql).run(...(op.params ?? [])); db.exec('COMMIT') } catch (error) { db.exec('ROLLBACK'); throw error } },
  }
  const blobs: BlobStore = {
    has: async rel => bytes.has(rel), writeBytes: async (rel, data) => { bytes.set(rel, data) }, readBytes: async rel => bytes.get(rel) ?? null,
    localUri: rel => 'test://' + rel, remove: async rel => { bytes.delete(rel) },
    downloadFromUrl: async (url, rel) => { if (failDownload) throw new Error('offline attachment'); const response = await fetch(url); assert(response.ok); bytes.set(rel, new Uint8Array(await response.arrayBuffer())) },
    uploadTo: async (url, rel, mime) => { const response = await fetch(url, { method: 'PUT', body: bytes.get(rel) as BodyInit, headers: { 'Content-Type': mime } }); assert(response.ok) },
  }
  return { db, sql, bytes, activate: () => configureSync({ sql, blobs, baseUrl, randomUUID: () => crypto.randomUUID() }), offlineDownloads: (value: boolean) => { failDownload = value } }
}
const desktop = client(), mobile = client()
const sync = async (device: ReturnType<typeof client>) => { device.activate(); await push(); await pull() }
try {
  await migrate(desktop.sql); await migrate(mobile.sql)
  await sync(mobile) // Cursor precedes an upload with an older device edit time.
  desktop.activate()
  const note = await createNote({ title: token, content: '# Offline desktop\n\n[[Target]]' })
  await desktop.sql.run('UPDATE notes SET updated_at = ? WHERE id = ?', ['2020-01-01T00:00:00.000Z', note.id])
  await sync(desktop); await sync(mobile)
  assert.equal((await getNote(note.id))?.content, '# Offline desktop\n\n[[Target]]')
  console.log('PASS: old offline edit arrives after a newer pull cursor')

  await updateNote(note.id, { title: token + ' renamed on phone', content: '# Mobile edit\n\n- [x] Done' })
  await sync(mobile); await sync(desktop)
  assert.equal((await getNote(note.id))?.content, '# Mobile edit\n\n- [x] Done')
  assert.equal((await getNote(note.id))?.title, token + ' renamed on phone')
  console.log('PASS: mobile edit and rename return to desktop')

  await deleteNote(note.id); await sync(desktop); await sync(mobile)
  assert.equal(await getNote(note.id), null)
  await restoreNote(note.id); await sync(mobile); await sync(desktop)
  assert(await getNote(note.id))
  console.log('PASS: delete and restore propagate in both directions')

  // B publishes an edit that A never saw, then A publishes a newer edit based
  // on the old shared version. Preserve B even though A wins the edit clock.
  mobile.activate(); await updateNote(note.id, { content: 'Concurrent phone text' })
  desktop.activate(); await updateNote(note.id, { content: 'Concurrent desktop text' })
  await sync(mobile); await sync(desktop); await sync(mobile)
  assert.equal((await getNote(note.id))?.content, 'Concurrent desktop text')
  assert((await listNotes()).some(n => n.title.startsWith(token) && n.title.includes('conflict copy') && n.content === 'Concurrent phone text'))
  console.log('PASS: newer concurrent upload preserves displaced server text')

  await sync(desktop)
  desktop.activate(); await updateNote(note.id, { content: 'Older desktop text' })
  mobile.activate(); await updateNote(note.id, { content: 'Newer phone text' })
  await sync(mobile); await sync(desktop); await sync(desktop); await sync(mobile)
  assert.equal((await getNote(note.id))?.content, 'Newer phone text')
  assert((await listNotes()).some(n => n.title.startsWith(token) && n.title.includes('conflict copy') && n.content === 'Older desktop text'))
  console.log('PASS: rejected offline upload preserves local text as a synced conflict copy')

  // WAB-226: a keystroke landing while an accepted upload is in flight builds on
  // the acknowledged revision. Replaying it must not resurface the device's own
  // earlier text as another conflict copy.
  mobile.activate(); await updateNote(note.id, { content: 'Phone typing 1' })
  const realFetch = globalThis.fetch
  globalThis.fetch = async (input, init) => { const response = await realFetch(input, init); if (String(input).endsWith('/api/sync/push')) await updateNote(note.id, { content: 'Phone typing 2' }); return response }
  try { await push() } finally { globalThis.fetch = realFetch }
  assert.equal(await countPending(), 1)
  await sync(mobile); await sync(desktop)
  assert.equal((await getNote(note.id))?.content, 'Phone typing 2')
  assert.equal((await listNotes()).filter(n => n.title.startsWith(token) && n.title.includes('conflict copy')).length, 2)
  console.log('PASS: an edit typed during an accepted upload replays without a conflict copy')

  desktop.activate()
  const imageBytes = Uint8Array.from([137, 80, 78, 71, 13, 10, 26, 10])
  const file = await createFileFromBytes(token + '.png', 'image/png', imageBytes)
  await updateNote(note.id, { content: '![](' + file.url + ')' })
  await sync(desktop)
  mobile.offlineDownloads(true); await sync(mobile)
  assert.equal((await mobile.sql.get<{ storage_cached: number }>('SELECT storage_cached FROM files WHERE id = ?', [file.id]))?.storage_cached, 0)
  mobile.offlineDownloads(false); await sync(mobile)
  assert.deepEqual(mobile.bytes.get('files/' + file.id + '/original.bin'), imageBytes)
  assert.equal((await mobile.sql.get<{ storage_cached: number }>('SELECT storage_cached FROM files WHERE id = ?', [file.id]))?.storage_cached, 1)
  assert.equal(await countPending(), 0)
  console.log('PASS: attachment upload/download and failed-cache retry after cursor advancement')
  console.log('Verified real Go API + PostgreSQL + MinIO with two independent SQLite clients.')
} finally { desktop.db.close(); mobile.db.close() }
