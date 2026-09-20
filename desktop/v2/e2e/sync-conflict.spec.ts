// WAB-226 — a note created on another device, then edited here while an upload
// is in flight, must not come back as a "(conflict copy …)" note. Port of
// desktop/e2e/sync-conflict.spec.ts: the built frontend syncs against an
// in-memory model of backend/internal/sync/service.go (Last-Write-Wins plus
// the displaced-text conflict copy), served through Playwright routes on the
// harness's API origin so a push can be held open mid-flight.
import { expect, test, type Page, type Route } from '@playwright/test'
import { closeBrowser, launch } from './harness'

type Note = { id: string; title: string; content: string; isPinned: boolean; isDeleted: boolean; createdAt: string; updatedAt: string; baseUpdatedAt?: string | null }

async function routeConflictApi(page: Page, apiUrl: string) {
  const notes = new Map<string, Note & { revision: number }>()
  let revision = 0
  const pushes: Note[][] = []
  let release: (() => void) | null = null
  let gate: Promise<void> | null = null
  const record = (n: Note) => { notes.set(n.id, { ...n, baseUpdatedAt: undefined, revision: ++revision }) }
  const reply = (route: Route, data: unknown) => route.fulfill({ status: 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify({ data }) })
  await page.route(apiUrl + '/api/sync/pull**', (route) => {
    const cursor = Number(new URL(route.request().url()).searchParams.get('cursor') ?? '0')
    return reply(route, { cursor: String(revision), serverTime: new Date().toISOString(), notes: [...notes.values()].filter(n => n.revision > cursor).map(({ revision: _r, ...n }) => n), files: [] })
  })
  await page.route(apiUrl + '/api/sync/push**', async (route) => {
    if (route.request().method() === 'OPTIONS') return route.fulfill({ status: 204, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } })
    const now = new Date().toISOString()
    const body = JSON.parse(route.request().postData() || '{}') as { notes?: Note[] }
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
    return reply(route, { serverTime: now, applied: { notes: applied, files: 0 }, notes: canonical })
  })
  return {
    notes, pushes, seed: record,
    hold: () => { gate = new Promise(r => { release = r }) },
    release: () => { release?.(); release = null; gate = null },
  }
}

test.afterAll(closeBrowser)

test('typing while an upload is in flight does not create a conflict copy of the note', async () => {
  const app = await launch()
  const errors: string[] = []
  try {
    const { page } = app
    const api = await routeConflictApi(page, app.api.url)
    const created = '2026-09-14T09:00:00.000Z'
    // Created on the computer: the phone only ever sees it through a pull.
    api.seed({ id: 'nyc-note', title: 'places in nyc to visit', content: 'Original list', isPinned: false, isDeleted: false, createdAt: created, updatedAt: created })
    page.on('pageerror', error => errors.push(String(error)))
    page.on('console', message => { if (message.type() === 'error') errors.push(message.text()) })
    // Restart the app against the model (the launch-time pull hit the default stub).
    await app.reload()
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
    // WebKit reports the benign "ResizeObserver loop completed" notice as a page error.
    expect(errors.filter((e) => !e.includes('ResizeObserver loop'))).toEqual([])
  } finally {
    await app.close()
  }
})
