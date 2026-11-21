#!/usr/bin/env node
// A stand-in for the Go API's notes sync, on loopback, for the simulator UI tests and for looking
// at the app with data in it. In memory only; never a real server, never a real note.
//
//   node mobile/notes/scripts/fake-api.mjs [port]        (0 / omitted = an ephemeral port)
//
// Prints `FAKE_API http://127.0.0.1:<port>` once it listens. FAKE_API_TOKEN=<token> makes every
// /api/* route require `Authorization: Bearer <token>` (401 otherwise), like RAVEN_API_TOKEN.
//
// The sync routes follow backend/internal/sync: GET /api/sync/pull?cursor=N (rows whose revision is
// past N, the cursor to send next), POST /api/sync/push (last write wins on updatedAt; the reply
// carries the canonical rows), PUT /api/sync/files/{id}/blob, GET /api/files/{id}/content|thumbnail.
// Conflict copies and the other fine rules are NOT modelled here: they are checked against the
// TypeScript engine (golden files) and against the real API (`npm run test:ravennotes:sync`).
//
// Test control (never part of the real API):
//   POST /__reset                      forget everything
//   POST /__seed  { notes, files }     upsert rows as if another device had pushed them
//   GET  /__state                      { notes, files, requests } as the server holds them
//   POST /__config { token, fail, delayMs }   change the token, fail routes (substring → status), slow replies
import { createServer } from 'node:http'

let revision = 0
let notes = new Map()
let files = new Map()
let blobs = new Map()
let requests = []
let config = { token: process.env.FAKE_API_TOKEN ?? '', fail: {}, delayMs: 0 }

// A 1×1 PNG, served for any image without uploaded bytes.
const PIXEL = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64')

const read = (req) => new Promise((resolve) => {
  const chunks = []
  req.on('data', (chunk) => chunks.push(chunk))
  req.on('end', () => resolve(Buffer.concat(chunks)))
})

function send(res, status, body, type = 'application/json') {
  const payload = Buffer.isBuffer(body) ? body : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body))
  res.writeHead(status, { 'Content-Type': type, 'Content-Length': payload.length })
  res.end(payload)
}
const data = (res, value) => send(res, 200, { data: value })
const fail = (res, status, code, message) => send(res, status, { error: { code, message }, code, message })

function upsertNote(row) {
  notes.set(row.id, { title: '', content: '', isPinned: false, isPublic: false, isDeleted: false, ...notes.get(row.id), ...row, revision: ++revision })
}
function upsertFile(row, base) {
  const merged = { mimeType: 'application/octet-stream', sizeBytes: 0, isPinned: false, isDeleted: false, hasThumbnail: false, ...files.get(row.id), ...row, revision: ++revision }
  if (row.contentBase64) blobs.set(row.id, Buffer.from(row.contentBase64, 'base64'))
  delete merged.contentBase64
  files.set(row.id, merged)
  return base
}
const noteWire = ({ revision: _r, ...note }) => note
const fileWire = (file, base) => ({
  id: file.id, name: file.name, mimeType: file.mimeType, sizeBytes: file.sizeBytes,
  url: `${base}/api/files/${file.id}/content`, thumbnailUrl: file.hasThumbnail ? `${base}/api/files/${file.id}/thumbnail` : null,
  isPinned: file.isPinned, isDeleted: file.isDeleted, createdAt: file.createdAt, updatedAt: file.updatedAt,
})

const server = createServer(async (req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1')
  const base = `http://${req.headers.host}`
  const body = await read(req)
  const path = url.pathname
  const json = () => (body.length ? JSON.parse(body.toString('utf8')) : {})

  // ---- test control ----
  if (path === '/__reset') {
    revision = 0; notes = new Map(); files = new Map(); blobs = new Map(); requests = []
    config = { token: process.env.FAKE_API_TOKEN ?? '', fail: {}, delayMs: 0 }
    return data(res, {})
  }
  if (path === '/__seed') {
    const seed = json()
    for (const note of seed.notes ?? []) upsertNote(note)
    for (const file of seed.files ?? []) upsertFile(file, base)
    return data(res, { revision })
  }
  if (path === '/__state') {
    return data(res, { revision, notes: [...notes.values()], files: [...files.values()].map((f) => ({ ...f, bytes: blobs.get(f.id)?.length ?? 0 })), requests })
  }
  if (path === '/__config') {
    config = { ...config, ...json() }
    return data(res, config)
  }
  if (path === '/health') return data(res, { status: 'ok' })

  requests.push({ method: req.method, path: path + url.search, authorization: req.headers.authorization ?? null })
  if (config.delayMs) await new Promise((resolve) => setTimeout(resolve, config.delayMs))
  for (const [match, status] of Object.entries(config.fail)) {
    if ((path + url.search).includes(match)) return fail(res, status, 'FAKE_FAILURE', `failing ${match} on request`)
  }

  // The file proxy routes stay open, like the real server (share pages embed them).
  const content = /^\/api\/files\/([^/]+)\/(content|thumbnail)$/.exec(path)
  if (content && req.method === 'GET') {
    const file = files.get(content[1])
    if (!file || file.isDeleted) return fail(res, 404, 'NOT_FOUND', 'file not found')
    if (content[2] === 'thumbnail') return send(res, 200, PIXEL, 'image/png')
    return send(res, 200, blobs.get(file.id) ?? PIXEL, blobs.has(file.id) ? file.mimeType : 'image/png')
  }

  if (path.startsWith('/api/') && config.token && req.headers.authorization !== `Bearer ${config.token}`) {
    return fail(res, 401, 'UNAUTHORIZED', 'missing or invalid api token')
  }

  if (path === '/api/sync/pull' && req.method === 'GET') {
    const after = Number(url.searchParams.get('cursor') ?? '0') || 0
    const changed = (rows) => [...rows.values()].filter((row) => row.revision > after).sort((a, b) => a.revision - b.revision)
    return data(res, {
      cursor: String(revision), serverTime: new Date().toISOString(),
      notes: changed(notes).map(noteWire), files: changed(files).map((file) => fileWire(file, base)),
    })
  }

  if (path === '/api/sync/push' && req.method === 'POST') {
    const push = json()
    const applied = { notes: 0, files: 0 }
    const canonical = []
    for (const incoming of push.notes ?? []) {
      const current = notes.get(incoming.id)
      // Last write wins on updatedAt; a stale write is answered with the row the server kept.
      if (!current || Date.parse(incoming.updatedAt) > Date.parse(current.updatedAt)) {
        const { baseUpdatedAt: _base, ...row } = incoming
        upsertNote(row)
        applied.notes++
      }
      canonical.push(noteWire(notes.get(incoming.id)))
    }
    for (const incoming of push.files ?? []) {
      const current = files.get(incoming.id)
      if (!current || Date.parse(incoming.updatedAt) > Date.parse(current.updatedAt)) {
        upsertFile(incoming, base)
        applied.files++
      }
    }
    return data(res, { serverTime: new Date().toISOString(), applied, notes: canonical })
  }

  const blob = /^\/api\/sync\/files\/([^/]+)\/blob$/.exec(path)
  if (blob && req.method === 'PUT') {
    if (!body.length) return fail(res, 400, 'VALIDATION', 'blob body is empty')
    blobs.set(blob[1], body)
    return data(res, { key: `files/${blob[1]}/original.${url.searchParams.get('ext') || 'bin'}`, hasThumbnail: url.searchParams.get('mime') === 'application/pdf' })
  }

  return send(res, 404, '404 page not found', 'text/plain')
})

server.listen(Number(process.argv[2] ?? 0) || 0, '127.0.0.1', () => {
  console.log(`FAKE_API http://127.0.0.1:${server.address().port}`)
})
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => server.close(() => process.exit(0)))
