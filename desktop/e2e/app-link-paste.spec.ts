// WAB-231 — one registry of app links. Pasting a URL of Claude, ChatGPT,
// Gemini, Notion, Slack, Linear, GitHub, Google Drive, Gmail or Outlook into a
// note writes `[label](url)`; once the cursor leaves the line the link renders
// as a badge marked `data-app=<id>`, and the persisted note is plain markdown.
// Drives the BUILT app; the Linear title lookup answers 404 (no account).
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')
// The Linear lookup below is answered with a 404 on purpose; Chromium logs
// that as a resource error.
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080|Failed to load resource: .*404/i

// One URL per app: [app id, url, expected label].
const APPS: Array<[string, string, string]> = [
  ['claude', 'https://claude.ai/chat/1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d', 'Claude'],
  ['chatgpt', 'https://chatgpt.com/c/67a1b2c3-d4e5-8f01-9a2b-3c4d5e6f7a8b', 'ChatGPT'],
  ['gemini', 'https://gemini.google.com/app/8f1c2d3e4a5b6c7d', 'Gemini'],
  ['notion', 'https://www.notion.so/acme/Roadmap-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d', 'Notion'],
  ['slack', 'https://acme.slack.com/archives/C024BE91L/p1700000000000123', '#C024BE91L'],
  ['linear', 'https://linear.app/wabarurse/issue/WAB-231/app-links', 'WAB-231'],
  ['github', 'https://github.com/wabarurse/twozero2/pull/41', 'wabarurse/twozero2#41'],
  ['google-drive', 'https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit', 'Google Doc'],
  ['gmail', 'https://mail.google.com/mail/u/0/#inbox/FMfcgzGxRdvQwLmPqSzTkVbNhJk', 'Gmail'],
  ['outlook', 'https://outlook.office.com/mail/inbox/id/AAQkADAwATY3ZmYAZS0', 'Outlook'],
]

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-app-link-paste-'))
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
  await page.route('**/api/connections/linear/issues/**', (route) =>
    route.fulfill({ status: 404, contentType: 'application/json', body: JSON.stringify({ code: 'NOT_FOUND', message: 'nope' }) }),
  )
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

test('pasting one URL per app writes [label](url) and renders an app badge', async () => {
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const token = `wab231-${Date.now().toString(36)}`
  await page.keyboard.type(token)
  await page.keyboard.press('Enter')

  // One line per app: "<id> <pasted link>", Enter after each.
  for (const [id, url] of APPS) {
    await page.keyboard.type(`${id} `)
    await pasteText(url)
    await page.keyboard.press('Enter')
  }
  // A URL of no app is pasted untouched.
  await page.keyboard.type('other ')
  await pasteText('https://example.com/x')
  await page.keyboard.press('Enter')

  // Every app line shows its badge (cursor is on the last, empty line).
  const expectedLines = [token, ...APPS.map(([id, , label]) => `${id} ${label}`), 'other https://example.com/x', '']
  await expect.poll(editorLines).toEqual(expectedLines)
  for (const [id, url, label] of APPS) {
    const badge = page.locator(`.cm-content .cm-app-link[data-app="${id}"]`)
    await expect(badge, id).toHaveCount(1)
    await expect(badge, id).toHaveText(label)
    await expect(badge, id).toHaveAttribute('data-href', url)
    await expect(badge, id).toHaveAttribute('data-link-rendered', '1')
    // The badge is a real badge: app mark (mask icon) + tint, not just coloured text.
    const style = await badge.evaluate((el) => {
      const before = getComputedStyle(el, '::before')
      return { display: getComputedStyle(el).display, mask: before.webkitMaskImage || before.maskImage, background: getComputedStyle(el).backgroundColor }
    })
    expect(style.display, id).toBe('inline-flex')
    expect(style.mask, id).toContain('data:image/svg+xml')
    expect(style.background, id).not.toBe('rgba(0, 0, 0, 0)')
  }
  await expect(page.locator('.cm-content .cm-app-link')).toHaveCount(APPS.length)
  // Linear keeps its WAB-217 hooks.
  await expect(page.locator('.cm-content .cm-linear-link')).toHaveAttribute('data-linear-issue', 'WAB-231')
  // The example.com link is a plain link, not a badge.
  const plain = page.locator('.cm-content [data-href="https://example.com/x"]')
  await expect(plain).toHaveCount(1)
  await expect(plain).not.toHaveClass(/cm-app-link/)

  // An explicit [text](url) keeps its text and gets the badge too; a bare URL
  // typed (or synced from mobile) renders as the label.
  await page.keyboard.type('explicit [the PR](https://github.com/wabarurse/twozero2/pull/41) and bare https://github.com/wabarurse/twozero2/commit/6869b45f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a done')
  await page.keyboard.press('Enter')
  expect((await editorLines()).slice(-2)).toEqual(['explicit the PR and bare wabarurse/twozero2@6869b45 done', ''])
  await expect(page.locator('.cm-content .cm-app-link[data-app="github"]')).toHaveCount(3)

  // Back on a badge line the raw markdown is shown for editing.
  await page.locator('.cm-content .cm-line', { hasText: 'github wabarurse/twozero2#41' }).click()
  await expect.poll(async () => (await editorLines())[7]).toBe('github [wabarurse/twozero2#41](https://github.com/wabarurse/twozero2/pull/41)')

  // What gets persisted is plain markdown.
  const expectedMarkdown = [
    token,
    ...APPS.map(([id, url, label]) => `${id} [${label}](${url})`),
    'other https://example.com/x',
    'explicit [the PR](https://github.com/wabarurse/twozero2/pull/41) and bare https://github.com/wabarurse/twozero2/commit/6869b45f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a done',
    '',
  ].join('\n')
  await expect.poll(() => savedNoteContent(token), { timeout: 15_000 }).toBe(expectedMarkdown)

  await page.screenshot({ path: join(tmpdir(), 'wab231-app-links.png') })
  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
