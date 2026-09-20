// WAB-45 — "notes url": every note already has a uuid, so Note options → Copy
// link puts that uuid on the API's public origin, where the backend serves a
// read-only web view. The graph header copies its own link, to a page that
// shows the shape with every note name hidden. Drives the BUILT app and reads
// the real system clipboard back through the main process.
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

test('Copy link puts the note’s share URL on the clipboard', async () => {
  const token = `wab45-${Date.now().toString(36)}`

  // A real backend on :8080 would sync in other notes, so find this one by token.
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(token)

  const noteId = async (): Promise<string | undefined> =>
    page.evaluate(async (tok) => {
      const rows = (await window.sync.db.all(
        'SELECT id FROM notes WHERE is_deleted = 0 AND content LIKE ?',
        [`%${tok}%`],
      )) as { id: string }[]
      return rows[0]?.id
    }, token)
  await expect.poll(noteId, { timeout: 5_000 }).toBeTruthy()
  const id = await noteId()

  await app.evaluate(({ clipboard }) => clipboard.writeText(''))
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Copy link', exact: true }).click()

  await expect(page.getByText('Link copied', { exact: false })).toBeVisible()
  // The link is the uuid on the API origin the renderer was built against.
  await expect
    .poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { timeout: 5_000 })
    .toBe(`http://localhost:8080/share/note/${id}`)

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
  const fatalConsole = consoleErrors.filter((m) => !/sync|fetch|ECONNREFUSED|Failed to load resource|net::ERR/i.test(m))
  expect(fatalConsole, `console.error(s): ${fatalConsole.join('\n')}`).toEqual([])
})

test('the graph header copies a link to the anonymous graph', async () => {
  await app.evaluate(({ clipboard }) => clipboard.writeText(''))
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await page.getByRole('button', { name: 'Copy link', exact: true }).click()

  await expect(page.getByText('names are hidden', { exact: false })).toBeVisible()
  // One link for the whole graph — it carries no note id, because the page it
  // opens carries no note names or ids either.
  await expect
    .poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { timeout: 5_000 })
    .toBe('http://localhost:8080/share/graph')

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
})
