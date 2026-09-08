import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'

// WAB-193: a markdown hyperlink `[text](url)` typed into a note renders as just
// its text once the cursor leaves the line, and clicking that text opens the
// URL in the system browser (renderer `window.open` → main-process
// `setWindowOpenHandler` → `shell.openExternal`). Headless runs never open the
// user's browser: the main process logs the intent instead, and that log line
// is what this spec asserts on. Drives the BUILT desktop app end to end.

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []
const mainStdout: string[] = []

const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: {
      ...process.env,
      IS_DEV: 'true',
      TWOZERO_USER_DATA_DIR: userData,
      ELECTRON_RENDERER_URL: '',
    },
  })
  app.process().stdout?.on('data', (chunk: Buffer) => mainStdout.push(chunk.toString()))
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

async function editorLines(): Promise<string[]> {
  return page.evaluate(() =>
    Array.from(document.querySelectorAll('.cm-content .cm-line')).map((l) => l.textContent ?? ''),
  )
}

async function savedNoteContent(token: string): Promise<string | null> {
  return page.evaluate(async (tok) => {
    const rows = await (window as unknown as {
      sync: { db: { all: <T>(sql: string, params?: unknown[]) => Promise<T[]> } }
    }).sync.db.all<{ content: string }>(
      'SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?',
      [`%${tok}%`],
    )
    return rows.length === 1 ? rows[0].content : null
  }, token)
}

test('a [text](url) link renders as its text and opens the URL when clicked', async () => {
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()

  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  // Unique token so a real backend's notes can never make the lookup ambiguous.
  const token = `wab193-${Date.now().toString(36)}`
  const url = `https://app.phoebe-staging.dev/outreaches/${token}`
  const raw = `see [here](${url}) now`
  await page.keyboard.type(raw)
  // closeBrackets may have auto-paired `]`/`)` — the raw source must still be exact.
  expect(await editorLines()).toEqual([raw])

  // Leave the line: the syntax folds away and only the link text remains.
  await page.keyboard.press('Enter')
  await page.keyboard.type('next')
  expect(await editorLines()).toEqual(['see here now', 'next'])

  const link = page.locator('.cm-content [data-href]')
  await expect(link).toHaveCount(1)
  await expect(link).toHaveText('here')
  await expect(link).toHaveAttribute('data-href', url)

  // Clicking the rendered link asks the main process to open it externally
  // (headless: it logs instead of launching the browser) …
  await link.click()
  await expect.poll(() => mainStdout.join('')).toContain(`not opening external URL ${url}`)

  // … without editing the note: the source is intact and the cursor stayed put.
  expect(await editorLines()).toEqual(['see here now', 'next'])
  await expect(page.locator('.cm-content')).toBeFocused()

  // Clicking elsewhere on the link's line reveals the raw markdown again.
  await page.locator('.cm-content .cm-line').first().click({ position: { x: 4, y: 8 } })
  expect((await editorLines())[0]).toBe(raw)

  // What gets persisted is the raw markdown, untouched.
  await expect.poll(() => savedNoteContent(token), { timeout: 15_000 }).toBe(`${raw}\nnext`)

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
