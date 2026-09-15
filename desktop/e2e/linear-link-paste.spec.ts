// WAB-217 — pasting a Linear issue URL into a note is detected and written as a
// tidy markdown link, `[WAB-217: <title>](url)` once the connected Linear
// account has resolved the title, and Linear links render as issue badges.
// Drives the BUILT app; the issue lookup is intercepted at the Playwright level.
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')
// The unknown-issue lookup below is answered with a 404 on purpose; Chromium
// logs that as a resource error.
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080|Failed to load resource: .*404/i

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []
const lookups: string[] = []

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-linear-paste-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.route('**/api/connections/linear/issues/**', (route) => {
    const url = new URL(route.request().url())
    const identifier = decodeURIComponent(url.pathname.split('/').pop()!)
    lookups.push(`${identifier}@${url.searchParams.get('workspace')}`)
    if (identifier !== 'WAB-217') {
      return route.fulfill({ status: 404, contentType: 'application/json', body: JSON.stringify({ code: 'NOT_FOUND', message: 'nope' }) })
    }
    return route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        data: { identifier, title: 'Support Linear links', url: 'https://linear.app/wabarurse/issue/WAB-217/linear', state: 'In Progress', workspace: 'wabarurse' },
      }),
    })
  })
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

async function editorLines(): Promise<string[]> {
  return page.evaluate(() => Array.from(document.querySelectorAll('.cm-content .cm-line')).map((l) => l.textContent ?? ''))
}

// What the user does: Cmd/Ctrl+V with the URL on the clipboard. Playwright
// cannot put text on the OS clipboard without clobbering the user's, so the
// paste event is dispatched on the editor exactly as Chromium would.
async function pasteText(text: string): Promise<void> {
  await page.evaluate((t) => {
    const dt = new DataTransfer()
    dt.setData('text/plain', t)
    const ev = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true })
    document.querySelector('.cm-content')!.dispatchEvent(ev)
  }, text)
}

async function savedNoteContent(token: string): Promise<string | null> {
  return page.evaluate(async (tok) => {
    const rows = await (window as unknown as { sync: { db: { all: <T>(sql: string, params?: unknown[]) => Promise<T[]> } } }).sync.db.all<{ content: string }>(
      'SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?',
      [`%${tok}%`],
    )
    return rows.length === 1 ? rows[0].content : null
  }, token)
}

test('a pasted Linear issue URL becomes a titled link and renders as an issue badge', async () => {
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const token = `wab217-${Date.now().toString(36)}`
  const url = 'https://linear.app/wabarurse/issue/WAB-217/linear'
  await page.keyboard.type(`${token} ticket `)
  await pasteText(url)

  // Detected on paste: the raw source is a markdown link, then the title arrives.
  const titled = `${token} ticket [WAB-217: Support Linear links](${url})`
  await expect.poll(editorLines).toEqual([titled])
  expect(lookups).toEqual(['WAB-217@wabarurse'])

  // Typing continues after the link, and once the cursor leaves the line only
  // the badge text is visible, marked as a Linear issue link.
  await page.keyboard.type(' done')
  await page.keyboard.press('Enter')
  await page.keyboard.type('next')
  expect(await editorLines()).toEqual([`${token} ticket WAB-217: Support Linear links done`, 'next'])
  const badge = page.locator('.cm-content .cm-linear-link')
  await expect(badge).toHaveCount(1)
  await expect(badge).toHaveText('WAB-217: Support Linear links')
  await expect(badge).toHaveAttribute('data-href', url)
  await expect(badge).toHaveAttribute('data-linear-issue', 'WAB-217')

  // An issue no account can see keeps the identifier-only link; a bare URL
  // (e.g. typed, or synced from mobile) renders as its identifier.
  await pasteText('https://linear.app/wabarurse/issue/ZZ-1')
  await expect.poll(editorLines).toEqual([`${token} ticket WAB-217: Support Linear links done`, 'next[ZZ-1](https://linear.app/wabarurse/issue/ZZ-1)'])
  await page.keyboard.press('Enter')
  await page.keyboard.type('bare https://linear.app/wabarurse/issue/WAB-5/slug here')
  await page.keyboard.press('Enter')
  expect(await editorLines()).toEqual([`${token} ticket WAB-217: Support Linear links done`, 'nextZZ-1', 'bare WAB-5 here', ''])
  await expect(page.locator('.cm-content .cm-linear-link')).toHaveCount(3)

  // Plain text and other URLs are pasted untouched.
  await pasteText('see https://example.com/x')
  expect((await editorLines())[3]).toBe('see https://example.com/x')

  // What gets persisted is plain markdown.
  await expect
    .poll(() => savedNoteContent(token), { timeout: 15_000 })
    .toBe(`${titled} done\nnext[ZZ-1](https://linear.app/wabarurse/issue/ZZ-1)\nbare https://linear.app/wabarurse/issue/WAB-5/slug here\nsee https://example.com/x`)

  await page.screenshot({ path: join(tmpdir(), 'wab217-linear-links.png') })
  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
