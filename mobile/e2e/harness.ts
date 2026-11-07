// Headless proxy for the Capacitor app. Playwright's WebKit — the engine of
// the iOS WKWebView — loads the BUILT frontend (dist/) at a phone viewport,
// and the two app-local native plugins are stood in for, with the same
// contract as ios/App/App/Native:
//  - `window.__RAVEN_NATIVE__`: SQLite through node:sqlite (bound like the
//    Swift plugin: integers as INTEGER), the Documents/ blob store and a cache
//    dir in a throwaway data dir, both served to the page over HTTP (as
//    Capacitor's file route does); share sheet, PDF export, clipboard and
//    external links recorded for assertions;
//  - `window.__RAVEN_HNOTE_CANVAS__`: the PencilKit canvas — mounts/updates
//    recorded, exports written as files, events injectable with `canvasEmit`.
// The real Capacitor bridge (src/lib/capacitorBridge.ts) runs on top of it.
// The Swift side is exercised on the simulator by `npm run test:ios`.
import { webkit, type Browser, type BrowserContext, type Page } from '@playwright/test'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'fs'
import { createServer, type Server } from 'http'
import type { AddressInfo } from 'net'
import { DatabaseSync } from 'node:sqlite'
import { tmpdir } from 'os'
import { dirname, extname, join, normalize, resolve } from 'path'
import { fileURLToPath } from 'url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
export const distDir = process.env.RAVEN_MOBILE_DIST ?? join(root, 'dist')
export const fixture = (name: string) => join(root, 'e2e', 'fixtures', name)

type SqlParam = string | number | null
type Row = Record<string, unknown>
/** `authorization` is the request's header, so a spec can prove the stored api token was sent (or not). */
export type ApiCall = { method: string; url: string; body: string; authorization?: string }
/** Return `reject(status)` to answer with an error status (e.g. 401 the way the real server does). */
export type ApiHandler = (req: ApiCall) => unknown | Promise<unknown> | undefined
export class ApiReject { constructor(readonly status: number, readonly body: unknown = { code: 'UNAUTHORIZED', message: 'api token missing or rejected' }) {} }
export const reject = (status: number, body?: unknown) => new ApiReject(status, body)

const MIME: Record<string, string> = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.woff': 'font/woff', '.png': 'image/png', '.svg': 'image/svg+xml', '.pdf': 'application/pdf', '.jpg': 'image/jpeg', '.json': 'application/json', '.mjs': 'text/javascript' }

function listen(server: Server): Promise<number> {
  return new Promise((done) => server.listen(0, '127.0.0.1', () => done((server.address() as AddressInfo).port)))
}

/** The backend: sync envelopes, empty lists for other GETs, `{}` otherwise — plus a spec's handler. */
async function startApi(api?: ApiHandler): Promise<{ server: Server; url: string; calls: ApiCall[] }> {
  const calls: ApiCall[] = []
  const server = createServer((req, res) => {
    let body = ''
    req.setEncoding('latin1')
    req.on('data', (chunk) => (body += chunk))
    req.on('end', () => void (async () => {
      const url = req.url ?? '/'
      const call: ApiCall = { method: req.method ?? 'GET', url, body }
      if (typeof req.headers.authorization === 'string') call.authorization = req.headers.authorization
      const cors = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' }
      // CORS preflights never reach the spec's handler (a one-shot reply must go to the real request).
      if (req.method === 'OPTIONS') { res.writeHead(204, cors); res.end(); return }
      calls.push(call)
      const now = new Date().toISOString()
      // Like the real server, /health answers outside the /api token guard.
      let data = url === '/health' ? { status: 'ok' } : await api?.(call)
      if (data instanceof ApiReject) {
        res.writeHead(data.status, { 'content-type': 'application/json', ...cors })
        res.end(JSON.stringify(data.body))
        return
      }
      if (data === undefined) {
        if (url.startsWith('/api/sync/pull')) data = { serverTime: now, notes: [], files: [] }
        else if (url.startsWith('/api/sync/push')) data = { serverTime: now, applied: { notes: 0, files: 0 } }
        else if (url.startsWith('/api/hnotes/sync/snapshot')) data = { serverTime: now, hnotes: [] }
        else if (url.startsWith('/api/hnotes/sync/push')) data = { serverTime: now }
        else if (call.method === 'GET') data = []
        else data = {}
      }
      res.writeHead(200, { 'content-type': 'application/json', ...cors })
      res.end(JSON.stringify({ data }))
    })())
  })
  const port = await listen(server)
  return { server, url: `http://127.0.0.1:${port}`, calls }
}

/** The stand-in for TwozeroNative + HnoteCanvas, over files in `dir`. */
export class NativeSide {
  readonly documents: string
  readonly cache: string
  readonly dbs = new Map<string, DatabaseSync>()
  base = ''
  shared: { name?: string; mime?: string; size: number }[] = []
  pdfs: { html: string; fileName: string }[] = []
  opened: string[] = []
  copiedText: string[] = []

  constructor(readonly dir: string) {
    this.documents = join(dir, 'Documents')
    this.cache = join(dir, 'Caches')
    mkdirSync(this.documents, { recursive: true })
    mkdirSync(this.cache, { recursive: true })
  }

  db(name: string): DatabaseSync {
    let db = this.dbs.get(name)
    if (!db) {
      mkdirSync(join(this.documents, 'SQLite'), { recursive: true })
      db = new DatabaseSync(join(this.documents, 'SQLite', name))
      db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;')
      this.dbs.set(name, db)
    }
    return db
  }

  private rows(name: string, sql: string, params: SqlParam[] = []): Row[] {
    const stmt = this.db(name).prepare(sql)
    const bound = params.map((p) => (typeof p === 'number' && Number.isInteger(p) ? BigInt(p) : p))
    if (!stmt.columns().length) { stmt.run(...bound); return [] }
    return (stmt.all(...bound) as Row[]).map((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, typeof v === 'bigint' ? Number(v) : v])))
  }

  /** Store-relative path → file; refuses to escape Documents/, like the plugin. */
  blob(rel: string): string {
    if (!rel || rel.startsWith('/') || rel.split('/').includes('..')) throw new Error('Invalid blob path ' + rel)
    return join(this.documents, rel)
  }

  /** A "file URL" the page holds (http://…/__docs/… or /__cache/…, or a plain path) → a path here. */
  path(url: string): string {
    const clean = url.split('?')[0]
    for (const [prefix, dir] of [['/__docs/', this.documents], ['/__cache/', this.cache]] as const) {
      const at = clean.indexOf(prefix)
      if (at >= 0) return join(dir, normalize(decodeURIComponent(clean.slice(at + prefix.length))).replace(/^(\.\.(\/|$))+/, ''))
    }
    return clean.startsWith('file://') ? fileURLToPath(clean) : clean
  }

  url(path: string): string {
    const rel = (dir: string) => path.slice(dir.length + 1).split('/').map(encodeURIComponent).join('/')
    if (path.startsWith(this.cache)) return `${this.base}/__cache/${rel(this.cache)}`
    return `${this.base}/__docs/${rel(this.documents)}`
  }

  private prepare(path: string) {
    mkdirSync(dirname(path), { recursive: true })
    rmSync(path, { recursive: true, force: true })
  }

  async call(op: string, a: Record<string, any>): Promise<unknown> {
    switch (op) {
      case 'config': return { documents: `${this.base}/__docs/`, cache: `${this.base}/__cache/`, selfTest: false }
      case 'dbAll': return { rows: this.rows(a.db, a.sql, a.params) }
      case 'dbRun': this.rows(a.db, a.sql, a.params); return null
      case 'dbExec': this.db(a.db).exec(a.sql); return null
      case 'dbBatch': {
        const db = this.db(a.db)
        db.exec('BEGIN IMMEDIATE')
        try { for (const o of a.ops) this.rows(a.db, o.sql, o.params); db.exec('COMMIT') } catch (e) { db.exec('ROLLBACK'); throw e }
        return null
      }
      case 'blobHas': return { exists: existsSync(this.blob(a.rel)) }
      case 'blobWrite': { const p = this.blob(a.rel); this.prepare(p); writeFileSync(p, Buffer.from(a.base64, 'base64')); return null }
      case 'blobRead': { const p = this.blob(a.rel); return { base64: existsSync(p) ? readFileSync(p).toString('base64') : null } }
      // Same contract as TwozeroNativePlugin: the web side's headers (the api
      // token for our own API) go on the wire verbatim; a non-2xx rejects with the status.
      case 'blobDownload': {
        const res = await fetch(a.url, { headers: a.headers ?? {} })
        if (!res.ok) throw new Error(`blob download failed (${res.status}): ${a.url}`)
        const p = this.blob(a.rel); this.prepare(p); writeFileSync(p, Buffer.from(await res.arrayBuffer()))
        return null
      }
      case 'blobUpload': {
        const p = this.blob(a.rel)
        if (!existsSync(p)) return null
        const res = await fetch(a.url, { method: 'PUT', body: readFileSync(p), headers: { 'content-type': a.contentType || 'application/octet-stream', ...(a.headers ?? {}) } })
        if (!res.ok) throw new Error(`blob upload failed (${res.status}): ${a.url}`)
        return null
      }
      case 'blobRemove': rmSync(this.blob(a.rel), { recursive: true, force: true }); return null
      case 'blobImport': { const to = this.blob(a.rel), from = this.path(a.from); this.prepare(to); if (a.copy) copyFileSync(from, to); else renameSync(from, to); return null }
      case 'blobRename': { const from = this.blob(a.from), to = this.blob(a.to); if (!existsSync(from)) return null; this.prepare(to); renameSync(from, to); return null }
      case 'blobCopy': { const from = this.blob(a.from), to = this.blob(a.to); if (!existsSync(from)) return { copied: false }; this.prepare(to); copyFileSync(from, to); return { copied: true } }
      case 'tempWrite': { const p = join(this.cache, 'twozero-tmp', a.name.replace(/\//g, '_')); this.prepare(p); writeFileSync(p, Buffer.from(a.base64, 'base64')); return { url: this.url(p) } }
      case 'fileRemove': rmSync(this.path(a.url), { recursive: true, force: true }); return null
      case 'exportPdf': this.pdfs.push({ html: a.html, fileName: a.fileName }); return { ok: true }
      case 'share': {
        const size = a.base64 ? Buffer.from(a.base64, 'base64').length : existsSync(this.path(a.url)) ? readFileSync(this.path(a.url)).length : -1
        this.shared.push({ name: a.name ?? a.url?.split('/').at(-1), mime: a.mime, size })
        return { ok: true }
      }
      case 'openExternal': this.opened.push(a.url); return null
      case 'copyText': this.copiedText.push(a.text); return null
      case 'copyImage': return null
      case 'writeReport': return null
      // ── HnoteCanvas: the native exports, as files ──
      case 'canvas.exportDrawingToFile': { const p = this.path(a.path); this.prepare(p); writeFileSync(p, 'pkdrawing:' + a.pageId); return null }
      case 'canvas.exportPreviewToFile': { const p = this.path(a.path); this.prepare(p); copyFileSync(fixture('attachment.png'), p); return null }
      case 'canvas.rasterizePdf': {
        const pdf = readFileSync(this.path(a.path), 'latin1')
        const count = (pdf.match(/\/Type\s*\/Page(?![s\w])/g) ?? []).length
        const out = this.path(a.outputDir)
        mkdirSync(out, { recursive: true })
        const pagePaths = Array.from({ length: count }, (_, i) => {
          const p = join(out, `page-${String(i + 1).padStart(4, '0')}.png`)
          copyFileSync(fixture('attachment.png'), p)
          return this.url(p)
        })
        return { pageCount: count, pagePaths }
      }
      case 'canvas.exportPagesToPdf': { const p = this.path(a.outputPath); this.prepare(p); writeFileSync(p, '%PDF-1.4 pages:' + a.pages.length); return { url: this.url(p) } }
      default: throw new Error('unknown native op ' + op)
    }
  }

  /** Files under a store-relative directory (for assertions). */
  list(rel: string): string[] {
    const dir = this.blob(rel)
    return existsSync(dir) ? readdirSync(dir, { recursive: true }).map(String) : []
  }
}

/** The built frontend + Documents/ and Caches/ (Capacitor's `_capacitor_file_` route). */
async function startStatic(native: NativeSide): Promise<{ server: Server; url: string }> {
  const server = createServer((req, res) => {
    const pathname = decodeURIComponent(new URL(req.url ?? '/', 'http://x').pathname)
    const file = pathname.startsWith('/__docs/') || pathname.startsWith('/__cache/') ? native.path(pathname) : join(distDir, normalize(pathname === '/' ? '/index.html' : pathname))
    if (!existsSync(file)) { res.writeHead(404); res.end(); return }
    res.writeHead(200, { 'content-type': MIME[extname(file)] ?? 'application/octet-stream', 'access-control-allow-origin': '*' })
    res.end(readFileSync(file))
  })
  const port = await listen(server)
  const url = `http://127.0.0.1:${port}`
  native.base = url
  return { server, url }
}

export type CanvasRecord = { mounts: number; unmounts: number; props: Record<string, any>; calls: [string, unknown][]; readyReports: { pageId: string; state: string }[] }

export type App = {
  page: Page
  native: NativeSide
  api: { url: string; calls: ApiCall[] }
  errors: string[]
  /** Every console line (type + text), for debugging a failing spec. */
  logs: string[]
  /** Reload the page (re-reads SQLite, like relaunching the app). */
  reload: () => Promise<void>
  /** What the page told the PencilKit canvas (latest merged props, call log). */
  canvas: () => Promise<CanvasRecord>
  /** Fire a native canvas event (drawingChanged, activePageChange, …). */
  canvasEmit: (event: string, data: Record<string, unknown>) => Promise<void>
  /** Stop the stand-in canvas from reporting its page ready by itself (it does so
   * right after every mount/update with pages, as the native view does once the
   * drawing/background/media are in) — the load-gate spec reports it by hand. */
  canvasHoldReady: () => Promise<void>
  close: () => Promise<void>
}

let browser: Browser | undefined

/** `apiToken` is stored the way Settings → api token stores it (per device, `twozero.apiToken`) before the app loads. */
export async function launch(options: { api?: ApiHandler; dir?: string; apiToken?: string } = {}): Promise<App> {
  if (!existsSync(join(distDir, 'index.html'))) throw new Error(`Built frontend not found at ${distDir}. Run \`npm run test:e2e\` (builds first).`)
  const dir = options.dir ?? mkdtempSync(join(tmpdir(), 'raven-mobile-e2e-'))
  const native = new NativeSide(dir)
  const api = await startApi(options.api)
  const web = await startStatic(native)
  browser ??= await webkit.launch()
  const context: BrowserContext = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true })
  const page = await context.newPage()
  const errors: string[] = []
  const logs: string[] = []
  page.on('pageerror', (error) => errors.push(String(error)))
  page.on('console', (message) => logs.push(message.type() + ' ' + message.text()))
  page.on('console', (message) => { if (message.type() === 'error' && !/Failed to load resource|\[apiFetch\]|sync (failed|bootstrap)|Background push|Scheduled/.test(message.text())) errors.push(message.text()) })
  await page.exposeBinding('__ravenNative', async (_source, op: string, args: Record<string, unknown>) => {
    const result = await native.call(op, args)
    if (op === 'config') return { ...(result as object), testApiBaseUrl: api.url }
    return result
  })
  if (options.apiToken !== undefined) await page.addInitScript((token) => localStorage.setItem('twozero.apiToken', token), options.apiToken)
  await page.addInitScript(() => {
    type Call = (op: string, args: Record<string, unknown>) => Promise<unknown>
    const call: Call = (op, args) => (window as unknown as { __ravenNative: Call }).__ravenNative(op, JSON.parse(JSON.stringify(args ?? {})))
    const ops = ['config', 'dbAll', 'dbRun', 'dbBatch', 'dbExec', 'blobHas', 'blobWrite', 'blobRead', 'blobDownload', 'blobUpload', 'blobRemove', 'blobImport', 'blobRename', 'blobCopy', 'tempWrite', 'fileRemove', 'exportPdf', 'share', 'openExternal', 'copyText', 'copyImage', 'writeReport']
    ;(window as any).__RAVEN_NATIVE__ = Object.fromEntries(ops.map((op) => [op, (args: Record<string, unknown>) => call(op, args)]))
    const record = { mounts: 0, unmounts: 0, props: {} as Record<string, unknown>, calls: [] as [string, unknown][], readyReports: [] as { pageId: string; state: string }[], holdReady: false }
    const listeners = new Map<string, Set<(data: unknown) => void>>()
    ;(window as any).__canvas = record
    ;(window as any).__canvasEmit = (event: string, data: unknown) => { for (const cb of listeners.get(event) ?? []) cb(data) }
    const log = (name: string, args: unknown) => { record.calls.push([name, JSON.parse(JSON.stringify(args ?? null))]) }
    // The native view says when the page under the viewport has its drawing,
    // background and media in; here that is "right after the pages arrive".
    const reportReady = () => {
      const pages = record.props.pages as { id: string }[] | undefined
      if (record.holdReady || !pages?.length) return
      const report = { pageId: pages[0].id, state: 'ready', ready: true, elapsedMs: 0 }
      record.readyReports.push({ pageId: report.pageId, state: report.state })
      setTimeout(() => (window as any).__canvasEmit('readyChanged', report), 0)
    }
    ;(window as any).__RAVEN_HNOTE_CANVAS__ = {
      mount: async (o: Record<string, unknown>) => { record.mounts++; record.props = { hidden: false, ...JSON.parse(JSON.stringify(o)) }; log('mount', o); reportReady() },
      update: async (o: Record<string, unknown>) => { Object.assign(record.props, JSON.parse(JSON.stringify(o))); log('update', o); if ('pages' in o) reportReady() },
      unmount: async () => { record.unmounts++; log('unmount', null) },
      exportDrawingToFile: async (o: Record<string, unknown>) => { log('exportDrawingToFile', o); await call('canvas.exportDrawingToFile', o) },
      exportPreviewToFile: async (o: Record<string, unknown>) => { log('exportPreviewToFile', o); await call('canvas.exportPreviewToFile', o) },
      undo: async (o: unknown) => log('undo', o),
      redo: async (o: unknown) => log('redo', o),
      scrollToPage: async (o: unknown) => log('scrollToPage', o),
      rasterizePdf: (o: Record<string, unknown>) => call('canvas.rasterizePdf', o),
      exportPagesToPdf: (o: Record<string, unknown>) => { log('exportPagesToPdf', o); return call('canvas.exportPagesToPdf', o) },
      // Only the simulator self-test grows a real canvas; here the size is a fixed stand-in.
      contentSize: async () => ({ width: 390, height: 505 }),
      canvasRect: async () => ({ x: 0, y: 0, width: 390, height: 505 }),
      panBy: async (o: unknown) => log('panBy', o),
      drawStroke: async (o: unknown) => log('drawStroke', o),
      addListener: async (event: string, cb: (data: unknown) => void) => {
        if (!listeners.has(event)) listeners.set(event, new Set())
        listeners.get(event)!.add(cb)
        return { remove: async () => { listeners.get(event)?.delete(cb) } }
      },
    }
  })
  await page.goto(web.url + '/')
  await page.locator('nav[aria-label="raven"]').waitFor()
  return {
    page,
    native,
    api,
    errors,
    logs,
    reload: async () => { await page.reload(); await page.locator('nav[aria-label="raven"]').waitFor() },
    canvas: () => page.evaluate(() => (window as any).__canvas as CanvasRecord),
    canvasEmit: (event, data) => page.evaluate(([e, d]) => (window as any).__canvasEmit(e, d), [event, data] as const),
    canvasHoldReady: () => page.evaluate(() => { (window as any).__canvas.holdReady = true }),
    close: async () => {
      await context.close()
      for (const db of native.dbs.values()) db.close()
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

/** Seed notes straight into SQLite (dirty, so sync would push them), then relaunch. */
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

/** Rows from the handwritten-notes database. */
export function hnoteRows<T = Row>(app: App, sql: string, params: SqlParam[] = []): T[] {
  const db = app.native.db('hnotes.db')
  return (db.prepare(sql).all(...params) as Row[]).map((r) => Object.fromEntries(Object.entries(r).map(([k, v]) => [k, typeof v === 'bigint' ? Number(v) : v]))) as T[]
}
