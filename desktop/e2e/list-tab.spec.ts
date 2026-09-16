import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'

// WAB-44: Tab on a markdown bullet nests it, Shift-Tab un-nests it, and focus
// never leaves the editor. WAB-227: a tab is four spaces, both when inserted on
// a plain line and when nesting a bullet. Drives the built desktop app end to end.

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []

// Without a backend the local-first sync engine logs a network failure and
// carries on (the stub API below answers when the port is free). Anything else
// on console.error is a bug.
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  // Isolated userData so the test's SQLite mirror never touches a real DB.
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

// CodeMirror renders one `.cm-line` per document line; strata keeps the raw
// markdown visible on the line that holds the cursor, which is the only line
// these assertions read.
async function editorLines(): Promise<string[]> {
  return page.evaluate(() =>
    Array.from(document.querySelectorAll('.cm-content .cm-line')).map((l) => l.textContent ?? ''),
  )
}

// The note is autosaved (debounced) into the main-process SQLite mirror via
// the preload bridge; read it back the same way the app does. The row is found
// by the unique token typed into it, so notes pulled from a backend that
// happens to be listening on the API port cannot make the lookup ambiguous.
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

async function focusIsInsideEditor(): Promise<boolean> {
  return page.evaluate(() => {
    const active = document.activeElement
    return !!active && !!active.closest('.cm-content')
  })
}

test('Tab nests a bullet, Shift-Tab un-nests it, focus stays in the editor', async () => {
  // Notes is the default view; the "+ New" button creates and selects a note.
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()

  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  // Plain (non-list) line: Tab inserts indentation instead of leaving the editor.
  await page.keyboard.type('plain')
  await page.keyboard.press('Home')
  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual(['    plain'])
  expect(await focusIsInsideEditor()).toBe(true)

  // Bullet line: Tab nests, Shift-Tab un-nests, focus never leaves the editor.
  const item = `item-${Date.now().toString(36)}`
  await page.keyboard.press('ControlOrMeta+A')
  await page.keyboard.type(`- ${item}`)
  expect(await editorLines()).toEqual([`- ${item}`])

  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])
  expect(await focusIsInsideEditor()).toBe(true)

  await page.keyboard.press('Shift+Tab')
  expect(await editorLines()).toEqual([`- ${item}`])
  expect(await focusIsInsideEditor()).toBe(true)

  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])

  // WAB-227: a second Tab nests one more four-space level; Shift-Tab takes
  // exactly one level back.
  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`        - ${item}`])
  await page.keyboard.press('Shift+Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])

  // The nested markdown is what gets persisted (debounced autosave into the
  // local SQLite mirror).
  await expect.poll(() => savedNoteContent(item), { timeout: 15_000 }).toBe(`    - ${item}`)

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
