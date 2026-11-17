// Headless proxy for the Tauri app. Playwright's WebKit — the engine Tauri uses on macOS — loads the
// BUILT frontend (dist/), and `window.__RAVEN_BRIDGE__` stands in for the
// Rust side with the same contract as src-tauri/src:
//  - SQLite through node:sqlite, bound like rusqlite (integers as INTEGER,
//    rows as objects keyed by column), in a throwaway data dir;
//  - the blob cache in that dir, served to the page over HTTP;
//  - PDF export through the REAL Tauri binary (`--print-pdf`), so the native
//    print path is what writes the file;
//  - deep links, external opens, the context menu and clipboard recorded so a
//    spec can assert on them.
// The Rust commands themselves are covered by `cargo test` (src-tauri).
import { webkit, type Browser, type BrowserContext, type Page } from '@playwright/test'
import type { RefineModel } from '@notes-engine/refine'
import { execFile } from 'child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'fs'
import { createServer, type Server } from 'http'
import type { AddressInfo } from 'net'
import { DatabaseSync } from 'node:sqlite'
import { tmpdir } from 'os'
import { dirname, extname, join, normalize, resolve } from 'path'
import { fileURLToPath } from 'url'
import { promisify } from 'util'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
// RAVEN_DESKTOP_DIST lets parallel runs pin their own copy of the build.
export const distDir = process.env.RAVEN_DESKTOP_DIST ?? join(root, 'dist')
export const binary = join(root, 'src-tauri', 'target', 'debug', 'raven-desktop')

type SqlParam = string | number | null
type Row = Record<string, unknown>
/** `authorization` is the request's header, so a spec can prove the stored api token was sent (or not). */
export type ApiCall = { method: string; url: string; body: string; authorization?: string }
/** Return `reject(status)` to answer with an error status (e.g. 401 the way the real server does). */
export type ApiHandler = (req: ApiCall) => unknown | undefined
export class ApiReject { constructor(readonly status: number, readonly body: unknown = { code: 'UNAUTHORIZED', message: 'api token missing or rejected' }) {} }
export const reject = (status: number, body?: unknown) => new ApiReject(status, body)
/** Return `raw(bytes, type)` to answer with a body as-is (an image the way `/api/hnotes/…/blobs/preview` serves one). */
export class ApiRaw { constructor(readonly bytes: Buffer, readonly contentType: string) {} }
export const raw = (bytes: Buffer, contentType: string) => new ApiRaw(bytes, contentType)
/** What the fake API hands back for `GET /api/connections/google/start` (asked for as JSON, with the api token); the app opens it. */
export const GOOGLE_CONSENT_URL = 'https://accounts.google.com/o/oauth2/auth?state=e2e'

const MIME: Record<string, string> = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.png': 'image/png', '.svg': 'image/svg+xml', '.pdf': 'application/pdf', '.jpg': 'image/jpeg', '.json': 'application/json', '.mjs': 'text/javascript' }

/** True for http(s)/ws(s) URLs on this machine and for non-network schemes (data:, blob:, about:). */
export function isLoopback(url: string): boolean {
  const parsed = new URL(url)
  if (!/^(https?|wss?):$/.test(parsed.protocol)) return true
  return ['localhost', '127.0.0.1', '[::1]'].includes(parsed.hostname)
}

function listen(server: Server): Promise<number> {
  return new Promise((done) => server.listen(0, '127.0.0.1', () => done((server.address() as AddressInfo).port)))
}

/**
 * The backend the app syncs with: the sync wire envelopes, empty lists for
 * other GETs, `{}` otherwise — plus whatever a spec's `api` handler returns.
 */
export async function startApi(api?: ApiHandler): Promise<{ server: Server; url: string; calls: ApiCall[] }> {
  const calls: ApiCall[] = []
  const server = createServer((req, res) => {
    let body = ''
    req.on('data', (chunk) => (body += chunk))
    req.on('end', () => {
      const url = req.url ?? '/'
      const call: ApiCall = { method: req.method ?? 'GET', url, body }
      if (typeof req.headers.authorization === 'string') call.authorization = req.headers.authorization
      const cors = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' }
      // CORS preflights never reach the spec's handler and are never recorded as API calls.
      if (req.method === 'OPTIONS') { res.writeHead(204, cors); res.end(); return }
      calls.push(call)
      const now = new Date().toISOString()
      // Like the real server, /health answers outside the /api token guard.
      let data = url === '/health' ? { status: 'ok' } : api?.(call)
      if (data instanceof ApiReject) {
        res.writeHead(data.status, { 'content-type': 'application/json', ...cors })
        res.end(JSON.stringify(data.body))
        return
      }
      if (data instanceof ApiRaw) {
        res.writeHead(200, { 'content-type': data.contentType, ...cors })
        res.end(data.bytes)
        return
      }
      if (data === undefined) {
        if (url.startsWith('/api/sync/pull')) data = { serverTime: now, notes: [], files: [] }
        else if (url.startsWith('/api/sync/push')) data = { serverTime: now, applied: { notes: 0, files: 0 } }
        else if (url === '/api/connections/google/start') data = { url: GOOGLE_CONSENT_URL }
        else if (call.method === 'GET') data = []
        else data = {}
      }
      res.writeHead(200, { 'content-type': 'application/json', ...cors })
      res.end(JSON.stringify({ data }))
    })
  })
  const port = await listen(server)
  return { server, url: `http://127.0.0.1:${port}`, calls }
}

/** The built frontend + the blob cache (`/__blob/<rel>`), like tauri:// and twozero-blob://. */
async function startStatic(blobRoot: string): Promise<{ server: Server; url: string }> {
  const server = createServer((req, res) => {
    const path = decodeURIComponent(new URL(req.url ?? '/', 'http://x').pathname)
    const file = path.startsWith('/__blob/') ? join(blobRoot, normalize(path.slice(8)).replace(/^(\.\.(\/|$))+/, '')) : join(distDir, normalize(path === '/' ? '/index.html' : path))
    if (!existsSync(file)) { res.writeHead(404); res.end(); return }
    res.writeHead(200, { 'content-type': MIME[extname(file)] ?? 'application/octet-stream', 'access-control-allow-origin': '*' })
    res.end(readFileSync(file))
  })
  const port = await listen(server)
  return { server, url: `http://127.0.0.1:${port}` }
}

class NativeSide {
  readonly db: DatabaseSync
  readonly blobs: string
  pdfs: { html: string; path: string }[] = []

  constructor(readonly dir: string) {
    this.db = new DatabaseSync(join(dir, 'twozero-dev.db'))
    this.db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;')
    this.blobs = join(dir, 'blobs-dev')
  }

  private bind(params: SqlParam[] = []) {
    return params.map((p) => (typeof p === 'number' && Number.isInteger(p) ? BigInt(p) : p))
  }

  private rows(sql: string, params?: SqlParam[]): Row[] {
    const stmt = this.db.prepare(sql)
    // `.all` runs any statement; rows come back as plain objects.
    return stmt.columns().length ? (stmt.all(...this.bind(params)) as Row[]).map((r) => ({ ...r })) : (stmt.run(...this.bind(params)), [])
  }

  blobPath(rel: string) {
    return join(this.blobs, normalize(rel).replace(/^(\.\.(\/|$))+/, ''))
  }

  async call(op: string, args: unknown[]): Promise<unknown> {
    switch (op) {
      case 'db.all': return this.rows(args[0] as string, args[1] as SqlParam[])
      case 'db.get': return this.rows(args[0] as string, args[1] as SqlParam[])[0] ?? null
      case 'db.run': this.rows(args[0] as string, args[1] as SqlParam[]); return null
      case 'db.execScript': this.db.exec(args[0] as string); return null
      case 'db.batch': {
        this.db.exec('BEGIN')
        try {
          for (const o of args[0] as { sql: string; params?: SqlParam[] }[]) this.rows(o.sql, o.params)
          this.db.exec('COMMIT')
        } catch (e) { this.db.exec('ROLLBACK'); throw e }
        return null
      }
      case 'blob.has': return existsSync(this.blobPath(args[0] as string))
      case 'blob.writeBytes': {
        const p = this.blobPath(args[0] as string)
        mkdirSync(dirname(p), { recursive: true })
        writeFileSync(p, Buffer.from(args[1] as number[]))
        return null
      }
      case 'blob.readBytes': {
        const p = this.blobPath(args[0] as string)
        return existsSync(p) ? [...readFileSync(p)] : null
      }
      // Same contract as blobs.rs: the renderer's headers (the api token for
      // our own API) go on the wire verbatim; a non-2xx rejects with the status.
      case 'blob.downloadFromUrl': {
        const res = await fetch(args[0] as string, { headers: (args[2] as Record<string, string> | undefined) ?? {} })
        if (!res.ok) throw new Error(`blob download failed (${res.status}): ${args[0]}`)
        return this.call('blob.writeBytes', [args[1], [...new Uint8Array(await res.arrayBuffer())]])
      }
      case 'blob.uploadTo': {
        const p = this.blobPath(args[1] as string)
        if (!existsSync(p)) return null
        const headers = { 'content-type': (args[2] as string) || 'application/octet-stream', ...((args[3] as Record<string, string> | undefined) ?? {}) }
        const res = await fetch(args[0] as string, { method: 'PUT', body: readFileSync(p), headers })
        if (!res.ok) throw new Error(`blob upload failed (${res.status}): ${args[0]}`)
        return null
      }
      case 'blob.remove': rmSync(this.blobPath(args[0] as string), { force: true }); return null
      case 'pdf.exportNote': {
        // The save dialog is the only stubbed step: the file lands in the data dir.
        const html = args[0] as string
        const out = join(this.dir, args[1] as string)
        const input = join(this.dir, 'print-input.html')
        writeFileSync(input, html)
        this.pdfs.push({ html, path: out })
        try {
          await promisify(execFile)(binary, ['--print-pdf', input, out], { env: { ...process.env, RAVEN_USER_DATA_DIR: join(this.dir, 'print-app') }, timeout: 60_000 })
          return { ok: true, path: out }
        } catch (error) {
          return { ok: false, error: String(error) }
        }
      }
      default: throw new Error('unknown native op ' + op)
    }
  }
}

export type App = {
  page: Page
  native: NativeSide
  api: { url: string; calls: ApiCall[] }
  errors: string[]
  /** Reload the page (re-reads SQLite). */
  reload: () => Promise<void>
  close: () => Promise<void>
}

let browser: Browser | undefined

/** `apiToken` is stored the way Settings → api token stores it (per device, `twozero.apiToken`) before the app loads. */
export async function launch(options: { api?: ApiHandler; dir?: string; apiToken?: string } = {}): Promise<App> {
  if (!existsSync(join(distDir, 'index.html'))) throw new Error(`Built frontend not found at ${distDir}. Run \`npm run test:e2e\` (builds first).`)
  const dir = options.dir ?? mkdtempSync(join(tmpdir(), 'raven-e2e-'))
  const native = new NativeSide(dir)
  const api = await startApi(options.api)
  const web = await startStatic(native.blobs)
  browser ??= await webkit.launch()
  const context: BrowserContext = await browser.newContext({ viewport: { width: 1280, height: 800 }, acceptDownloads: true })
  const page = await context.newPage()
  const errors: string[] = []
  // A reload while the startup sync pull is still in flight makes WebKit report the aborted
  // request as a CORS failure; it is navigation, not a bug, so a spec's reload-heavy setup ignores it.
  const reloadArtifact = (message: string) => /Fetch API cannot load .*\/api\/sync\/.* due to access control checks/.test(message)
  page.on('pageerror', (error) => { if (!reloadArtifact(String(error))) errors.push(String(error)) })
  // A build with no env bakes the PRODUCTION API URL in (shared/ui/src/lib/apiUrl.ts); the stub
  // bridge below pins the page to the loopback API instead. Should that ever come undone, every
  // request that leaves this machine is an error a spec sees, not a quiet write to real data.
  page.on('request', (request) => { if (!isLoopback(request.url())) errors.push(`request left loopback: ${request.method()} ${request.url()}`) })
  await page.exposeBinding('__ravenNative', async (_source, op: string, args: unknown[]) => native.call(op, args))
  if (options.apiToken !== undefined) await page.addInitScript((token) => localStorage.setItem('twozero.apiToken', token), options.apiToken)
  await page.addInitScript(({ apiUrl, blobBase }) => {
    type Native = (op: string, args: unknown[]) => Promise<unknown>
    const call = (op: string, ...args: unknown[]) => (window as unknown as { __ravenNative: Native }).__ravenNative(op, args)
    const listeners = new Set<(link: unknown) => void>()
    const record: { opened: string[]; copied: number[]; copiedText: string[]; saved: { name: string; size: number }[]; menus: string[][]; pending: unknown[]; apiKeys: string[] } = { opened: [], copied: [], copiedText: [], saved: [], menus: [], pending: [], apiKeys: [] }
    ;(window as unknown as { __native: typeof record }).__native = record
    ;(window as unknown as { __emitDeepLink: (link: unknown) => void }).__emitDeepLink = (link) => { record.pending.push(link); for (const cb of listeners) cb(link) }
    window.__RAVEN_BRIDGE__ = {
      config: async () => ({ testApiBaseUrl: apiUrl, headless: true }),
      db: {
        all: (sql, params) => call('db.all', sql, params ?? []) as never,
        get: async (sql, params) => ((await call('db.get', sql, params ?? [])) ?? undefined) as never,
        run: (sql, params) => call('db.run', sql, params ?? []) as never,
        batch: (ops) => call('db.batch', ops) as never,
        execScript: (sql) => call('db.execScript', sql) as never,
      },
      blob: {
        has: (rel) => call('blob.has', rel) as never,
        writeBytes: (rel, bytes) => call('blob.writeBytes', rel, Array.from(bytes)) as never,
        readBytes: async (rel) => { const b = (await call('blob.readBytes', rel)) as number[] | null; return b ? new Uint8Array(b) : null },
        downloadFromUrl: (url, rel, headers) => call('blob.downloadFromUrl', url, rel, headers ?? {}) as never,
        uploadTo: (url, rel, ct, headers) => call('blob.uploadTo', url, rel, ct, headers ?? {}) as never,
        remove: (rel) => call('blob.remove', rel) as never,
        localUri: (rel) => blobBase + rel.split('/').map(encodeURIComponent).join('/'),
      },
      pdf: { exportNote: (html, name) => call('pdf.exportNote', html, name) as never },
      deepLink: {
        onDeepLink: (cb) => { listeners.add(cb as never); return () => listeners.delete(cb as never) },
        consumePending: async () => (record.pending.shift() ?? null) as never,
      },
      openExternal: async (url) => { record.opened.push(url) },
      copyImage: async (png) => { record.copied.push(png.length) },
      copyText: async (text) => { record.copiedText.push(text) },
      saveFile: async (bytes, name) => { record.saved.push({ name, size: bytes.length }); return { ok: true, path: name } },
      contextMenu: async (items) => { record.menus.push(items.map((i) => i.text)); (window as unknown as { __menuItems: typeof items }).__menuItems = items },
      // WAB-248: no Claude call in e2e — a spec scripts a model on window.__RAVEN_REFINE_MODEL__
      // (with an optional `setApiKey` to see what Settings saved); the keys saved land in record.apiKeys.
      refine: {
        model: () => (window as unknown as { __RAVEN_REFINE_MODEL__?: RefineModel }).__RAVEN_REFINE_MODEL__
          ?? { name: 'Scripted', isInstalled: async () => false, remove: async () => {}, load: async () => { throw new Error('no refine model scripted') }, complete: async () => '' },
        setApiKey: async (key) => {
          record.apiKeys.push(key)
          await (window as unknown as { __RAVEN_REFINE_MODEL__?: { setApiKey?: (key: string) => Promise<void> } }).__RAVEN_REFINE_MODEL__?.setApiKey?.(key)
        },
      },
    }
  }, { apiUrl: api.url, blobBase: web.url + '/__blob/' })
  await page.goto(web.url + '/')
  await page.locator('nav[aria-label="raven"]').waitFor()
  return {
    page,
    native,
    api,
    errors,
    reload: async () => { await page.reload(); await page.locator('nav[aria-label="raven"]').waitFor() },
    close: async () => {
      await context.close()
      native.db.close()
      await new Promise((done) => api.server.close(done))
      await new Promise((done) => web.server.close(done))
      if (!options.dir) rmSync(dir, { recursive: true, force: true })
    },
  }
}

export async function closeBrowser(): Promise<void> {
  await browser?.close()
  browser = undefined
}

/** Seed notes straight into SQLite (dirty, so sync would push them). */
export async function seedNotes(app: App, notes: [id: string, title: string, content: string][]): Promise<void> {
  await app.page.evaluate(async (rows) => {
    const now = new Date().toISOString()
    for (const [id, title, body] of rows) {
      await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, body, now, now])
    }
  }, notes)
  await app.reload()
}

export async function noteContent(app: App, id: string): Promise<string | undefined> {
  return app.page.evaluate(async (noteId) => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', [noteId]))[0]?.content, id)
}

/** Pick the mode in the note menu's "view mode" select, then close the menu. */
export async function setNoteMode(page: Page, mode: 'live' | 'source' | 'read' | 'live preview' | 'reading', menu = 'note options') {
  const value = mode === 'live preview' ? 'live' : mode === 'reading' ? 'read' : mode
  await page.getByRole('button', { name: menu, exact: true }).click()
  const label = { live: 'live', source: 'source', read: 'reading' }[value]
  await page.getByRole('radiogroup', { name: menu === 'note options' ? 'view mode' : 'split view mode', exact: true }).getByRole('radio', { name: label, exact: true }).click()
  await page.keyboard.press('Escape')
}
