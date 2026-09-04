// WAB-122 — Cmd/Ctrl+L inserts a task checkbox in the notes editor, and the
// checkbox toggles on click. Runs the BUILT app (electron-vite build → out/)
// with an isolated userData dir so it never touches real notes.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { createServer, type Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'

declare global {
  interface Window {
    sync: { db: { all: (sql: string, params?: unknown[]) => Promise<unknown[]> } }
  }
}

const desktopDir = join(__dirname, '..')
const mainEntry = join(desktopDir, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userDataDir: string
let stubApi: Server | null = null

// The renderer bakes VITE_API_URL at build time (default http://localhost:8080).
// The notes screen's links header queries the API and `throwOnError` routes a
// dead backend into the screen's error boundary, so an offline run never reaches
// the editor. When nothing listens on 8080 we host a minimal stub: empty lists
// for every GET, the sync wire envelopes for pull/push, `{data:{}}` otherwise.
// If a real backend is already up, the test uses it instead.
function startStubApi(port: number): Promise<Server | null> {
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      const url = req.url ?? '/'
      const now = new Date().toISOString()
      let data: unknown
      if (url.startsWith('/api/sync/pull')) data = { serverTime: now, notes: [], files: [] }
      else if (url.startsWith('/api/sync/push')) data = { serverTime: now, applied: { notes: 0, files: 0 } }
      else if (req.method === 'GET') data = []
      else data = {}
      req.resume()
      req.on('end', () => {
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ data }))
      })
    })
    server.once('error', () => resolve(null)) // EADDRINUSE → a real backend is running
    server.listen(port, '127.0.0.1', () => resolve(server))
  })
}
const pageErrors: string[] = []
const consoleErrors: string[] = []

test.beforeAll(async () => {
  // A missing build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(mainEntry)) {
    throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  }
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [desktopDir],
    env: {
      ...process.env,
      TWOZERO_USER_DATA_DIR: userDataDir,
    },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await new Promise<void>((done) => (stubApi ? stubApi.close(() => done()) : done()))
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})

test('Cmd/Ctrl+L creates a - [ ] checkbox that toggles on click', async () => {
  // Notes is the default view; create a fresh note and focus its editor.
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type('buy milk')

  const modifier = process.platform === 'darwin' ? 'Meta' : 'Control'
  await page.keyboard.press(`${modifier}+l`)

  // The raw markdown now carries the task marker …
  await expect.poll(() => editor.evaluate((el) => (el as HTMLElement).innerText)).toContain('buy milk')
  const checkbox = page.locator('input.cm-task-checkbox')
  await expect(checkbox).toHaveCount(1)
  await expect(checkbox).not.toBeChecked()

  // … and clicking the rendered checkbox checks it, clicking again unchecks it.
  await checkbox.click()
  await expect(page.locator('input.cm-task-checkbox')).toBeChecked()
  await page.locator('input.cm-task-checkbox').click()
  await expect(page.locator('input.cm-task-checkbox')).not.toBeChecked()

  // The marker is what the editor persisted: the note autosaves (debounced) into
  // the on-device SQLite mirror, readable through the preload bridge.
  const persisted = () =>
    page.evaluate(async () => {
      const rows = (await window.sync.db.all('SELECT content FROM notes WHERE is_deleted = 0')) as {
        content: string
      }[]
      return rows.map((r) => r.content)
    })
  await expect.poll(persisted, { timeout: 5_000 }).toEqual(['- [ ] buy milk'])

  // Pressing the shortcut again on the task line checks it via the keyboard.
  await editor.click()
  await page.keyboard.press(`${modifier}+l`)
  await expect(page.locator('input.cm-task-checkbox')).toBeChecked()
  await expect.poll(persisted, { timeout: 5_000 }).toEqual(['- [x] buy milk'])

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
  const fatalConsole = consoleErrors.filter((m) => !/sync|fetch|ECONNREFUSED|Failed to load resource|net::ERR/i.test(m))
  expect(fatalConsole, `console.error(s): ${fatalConsole.join('\n')}`).toEqual([])
})
