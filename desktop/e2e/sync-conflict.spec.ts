// WAB-226 — a note created on another device, then edited here while an upload
// is in flight, must not come back as a "(conflict copy …)" note. Runs the
// BUILT app against an in-memory model of backend/internal/sync/service.go
// (Last-Write-Wins plus the displaced-text conflict copy) so the spec sees the
// exact server behaviour without a Postgres stack.
import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'node:fs'
import { createServer, type Server } from 'node:http'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

declare global {
  interface Window {
    sync: { db: { all: <T>(sql: string, params?: unknown[]) => Promise<T[]> } }
  }
}

type Note = { id: string; title: string; content: string; isPinned: boolean; isDeleted: boolean; createdAt: string; updatedAt: string; baseUpdatedAt?: string | null }

function startConflictApi() {
  const notes = new Map<string, Note & { revision: number }>()
  let revision = 0
  const pushes: Note[][] = []
  let release: (() => void) | null = null
  let gate: Promise<void> | null = null
  const record = (n: Note) => { notes.set(n.id, { ...n, baseUpdatedAt: undefined, revision: ++revision }) }
  const server = createServer((req, res) => {
    const url = req.url ?? '/'
    const chunks: Buffer[] = []
    req.on('data', chunk => chunks.push(chunk))
    req.on('end', async () => {
      const now = new Date().toISOString()
      let data: unknown = req.method === 'GET' ? [] : {}
      if (url.startsWith('/api/sync/pull')) {
        const cursor = Number(new URL(url, 'http://x').searchParams.get('cursor') ?? '0')
        data = { cursor: String(revision), serverTime: now, notes: [...notes.values()].filter(n => n.revision > cursor).map(({ revision: _r, ...n }) => n), files: [] }
      } else if (url.startsWith('/api/sync/push')) {
        const body = JSON.parse(Buffer.concat(chunks).toString() || '{}') as { notes?: Note[] }
        const incoming = body.notes ?? []
        pushes.push(incoming)
        if (gate) await gate
        let applied = 0
        const canonical: Note[] = []
        for (const n of incoming) {
          const old = notes.get(n.id)
          // Mirrors service.go: a newer edit based on an older revision displaces server text → keep a copy.
          if (old && n.baseUpdatedAt && Date.parse(n.baseUpdatedAt) !== Date.parse(old.updatedAt) && Date.parse(n.updatedAt) > Date.parse(old.updatedAt) && !old.isDeleted && (old.content !== n.content || old.title !== n.title || n.isDeleted)) {
            record({ id: 'copy-' + revision, title: old.title + ' (conflict copy ' + now.replace('T', ' ').replace(/:/g, '-').replace('Z', '') + ')', content: old.content, isPinned: false, isDeleted: false, createdAt: now, updatedAt: now })
          }
          if (!old || Date.parse(n.updatedAt) > Date.parse(old.updatedAt)) { record(n); applied++ }
          const { revision: _r, ...saved } = notes.get(n.id)!
          canonical.push(saved)
        }
        data = { serverTime: now, applied: { notes: applied, files: 0 }, notes: canonical }
      }
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ data }))
    })
  })
  return new Promise<{ server: Server; port: number; notes: typeof notes; pushes: Note[][]; seed: (n: Note) => void; hold: () => void; release: () => void }>(done => {
    server.listen(0, '127.0.0.1', () => done({
      server, port: (server.address() as { port: number }).port, notes, pushes, seed: record,
      hold: () => { gate = new Promise(r => { release = r }) },
      release: () => { release?.(); release = null; gate = null },
    }))
  })
}

test('typing while an upload is in flight does not create a conflict copy of the note', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-sync-conflict-'))
  const api = await startConflictApi()
  const created = '2026-09-14T09:00:00.000Z'
  // Created on the computer: the phone only ever sees it through a pull.
  api.seed({ id: 'nyc-note', title: 'places in nyc to visit', content: 'Original list', isPinned: false, isDeleted: false, createdAt: created, updatedAt: created })
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, TWOZERO_TEST_API_URL: `http://127.0.0.1:${api.port}`, ELECTRON_RENDERER_URL: '' } })
  const errors: string[] = []
  try {
    const page = await app.firstWindow()
    page.on('pageerror', error => errors.push(String(error)))
    page.on('console', message => { if (message.type() === 'error') errors.push(message.text()) })
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.getByText('places in nyc to visit', { exact: true }).first().click()
    const editor = page.locator('.notes-editor .cm-content').first()
    await expect(editor).toContainText('Original list')
    const localContent = () => page.evaluate(async () => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', ['nyc-note']))[0]?.content ?? '')

    // First burst: saved locally, then pushed after the debounce. Hold that push open.
    api.hold()
    await editor.click()
    await page.keyboard.press('ControlOrMeta+End')
    await page.keyboard.type(' first')
    await expect.poll(() => api.pushes.length).toBe(1)
    expect(api.pushes[0][0].content).toContain('first')

    // Second burst lands while the first upload is still in flight.
    await page.keyboard.type(' second')
    await expect.poll(localContent).toContain('first second')
    api.release()
    await expect.poll(() => api.notes.get('nyc-note')?.content).toContain('first')

    // A later keystroke pushes the mid-flight edit; its base must be the revision the server acknowledged.
    await page.keyboard.type(' third')
    await expect.poll(() => api.notes.get('nyc-note')?.content, { timeout: 20_000 }).toContain('first second third')
    expect(api.pushes.length).toBeGreaterThanOrEqual(2)
    expect([...api.notes.values()].map(n => n.title)).toEqual(['places in nyc to visit'])
    // The app pulls after every push: local state must match the server, with no copy either.
    await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ value: string }>('SELECT value FROM sync_state WHERE key = ?', ['revision_cursor']))[0]?.value), { timeout: 20_000 }).toBe(String(api.notes.get('nyc-note')!.revision))
    expect(await page.evaluate(() => window.sync.db.all<{ title: string }>("SELECT title FROM notes WHERE title LIKE '%conflict copy%'"))).toEqual([])
    expect(await page.evaluate(() => window.sync.db.all<{ n: number }>('SELECT COUNT(*) AS n FROM notes WHERE dirty = 1'))).toEqual([{ n: 0 }])
    expect(errors).toEqual([])
  } finally {
    await app.close()
    await new Promise<void>(done => api.server.close(() => done()))
    rmSync(userData, { recursive: true, force: true })
  }
})
