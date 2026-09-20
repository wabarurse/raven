// WAB-45 — a note is PRIVATE until published. "Make public" flips the flag,
// "Open in browser" hands the note's /share/note/{uuid} URL to the system
// browser, and it is disabled while the note is private (the server 404s it).
// The graph has its own link, to a page that hides every note name. Headless
// runs never open the user's browser: the main process logs the intent, and
// that log line is what this spec asserts on. Drives the BUILT app.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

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
const pageErrors: string[] = []
const consoleErrors: string[] = []
const mainStdout: string[] = []

test.beforeAll(async () => {
  // A missing build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(mainEntry)) {
    throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  }
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [desktopDir],
    env: { ...process.env, TWOZERO_USER_DATA_DIR: userDataDir },
  })
  app.process().stdout?.on('data', (chunk) => mainStdout.push(String(chunk)))
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})

test('a note is private until published, and only then opens in the browser', async () => {
  const token = `wab45-${Date.now().toString(36)}`

  // A real backend on :8080 would sync in other notes, so find this one by token.
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(token)

  const noteRow = async (): Promise<{ id: string; is_public: number } | undefined> =>
    page.evaluate(async (tok) => {
      const rows = (await window.sync.db.all(
        'SELECT id, is_public FROM notes WHERE is_deleted = 0 AND content LIKE ?',
        [`%${tok}%`],
      )) as { id: string; is_public: number }[]
      return rows[0]
    }, token)
  await expect.poll(noteRow, { timeout: 5_000 }).toBeTruthy()
  const id = (await noteRow())!.id

  // A new note is private, so there is no page to open.
  expect((await noteRow())!.is_public).toBe(0)
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await expect(page.getByRole('menuitem', { name: 'Open in browser', exact: true })).toBeDisabled()

  // Publishing it flips the stored flag and enables the action.
  await page.getByRole('menuitem', { name: 'Make public', exact: true }).click()
  await expect.poll(async () => (await noteRow())!.is_public, { timeout: 5_000 }).toBe(1)

  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Open in browser', exact: true }).click()
  await expect
    .poll(() => mainStdout.join(''), { timeout: 5_000 })
    .toContain(`not opening external URL http://localhost:8080/share/note/${id}`)

  // Un-publishing takes the page away again.
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Make private', exact: true }).click()
  await expect.poll(async () => (await noteRow())!.is_public, { timeout: 5_000 }).toBe(0)
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await expect(page.getByRole('menuitem', { name: 'Open in browser', exact: true })).toBeDisabled()
  await page.keyboard.press('Escape')

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
  const fatalConsole = consoleErrors.filter((m) => !/sync|fetch|ECONNREFUSED|Failed to load resource|net::ERR/i.test(m))
  expect(fatalConsole, `console.error(s): ${fatalConsole.join('\n')}`).toEqual([])
})

test('the graph header opens the anonymous graph, with no note published', async () => {
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await page.getByRole('button', { name: 'Open in browser', exact: true }).click()

  // One link for the whole graph — no note id, because the page it opens
  // carries no note names or ids either, published or not.
  await expect
    .poll(() => mainStdout.join(''), { timeout: 5_000 })
    .toContain('not opening external URL http://localhost:8080/share/graph')

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
})
