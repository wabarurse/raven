// WAB-230 — the Linear login (API-key form + account list) is gone from
// Settings, but a Linear issue URL pasted into a note is still detected and
// rendered as an issue badge. Drives the BUILT app; the connections API is
// intercepted at the Playwright level so the spec owns the "database".
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')
// The issue lookup below is answered with a 404 on purpose (no account can
// resolve it); Chromium logs that as a resource error.
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080|Failed to load resource: .*404/i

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
  userData = mkdtempSync(join(tmpdir(), 'twozero-linear-settings-'))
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
  // A Linear row may still exist server-side from before WAB-230; Settings
  // must not surface it (nor any way to add another).
  await page.route('**/api/connections', (route) =>
    route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({
        data: [
          {
            id: 'linear-1',
            application: 'linear',
            scopes: ['read'],
            displayName: 'richard@example.com',
            tokenExpiresAt: null,
            workspace: 'wabarurse',
            createdAt: '2026-09-15T00:00:00Z',
            updatedAt: '2026-09-15T00:00:00Z',
          },
        ],
      }),
    }),
  )
  await page.route('**/api/connections/linear/issues/**', (route) =>
    route.fulfill({ status: 404, contentType: 'application/json', body: JSON.stringify({ code: 'NOT_FOUND', message: 'no Linear account connected' }) }),
  )
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

async function pasteText(text: string): Promise<void> {
  await page.evaluate((t) => {
    const dt = new DataTransfer()
    dt.setData('text/plain', t)
    const ev = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true })
    document.querySelector('.cm-content')!.dispatchEvent(ev)
  }, text)
}

test('Settings has no Linear login, yet a pasted Linear URL still becomes an issue badge', async () => {
  await page.getByRole('button', { name: 'Settings' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()

  // Google is untouched.
  await expect(page.getByText('Google', { exact: true })).toBeVisible()
  await expect(page.getByRole('button', { name: 'Connect', exact: true })).toBeVisible()

  // No Linear card: no region, no API-key input, no Connect Linear button, no
  // account list — even though the backend still reports a Linear row.
  await expect(page.getByRole('region', { name: 'Linear' })).toHaveCount(0)
  await expect(page.getByRole('button', { name: 'Connect Linear' })).toHaveCount(0)
  await expect(page.getByLabel(/API key/i)).toHaveCount(0)
  await expect(page.locator('input[type="password"]')).toHaveCount(0)
  await expect(page.getByText(/Linear/)).toHaveCount(0)
  await expect(page.getByText('richard@example.com')).toHaveCount(0)
  await expect(page.getByRole('button', { name: /Disconnect richard@example\.com/ })).toHaveCount(0)
  await page.screenshot({ path: join(tmpdir(), 'wab230-settings.png') })

  // The custom Linear tag in notes stays: paste a ticket URL, get the badge.
  await page.getByRole('button', { name: 'Notes' }).click()
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  const token = `wab230-${Date.now()}`
  await page.keyboard.type(`${token} see `)
  await pasteText('https://linear.app/wabarurse/issue/WAB-230/remove-linear-login')
  // Detected without any account: the identifier-only link is written at once.
  await expect(editor).toContainText(`${token} see [WAB-230](https://linear.app/wabarurse/issue/WAB-230/remove-linear-login)`)
  // Once the cursor leaves the line, only the badge is shown.
  await page.keyboard.press('Enter')
  await page.keyboard.type('next')
  const badge = page.locator('.cm-content .cm-linear-link')
  await expect(badge).toHaveCount(1)
  await expect(badge).toHaveText('WAB-230')
  await expect(badge).toHaveAttribute('data-linear-issue', 'WAB-230')
  await page.screenshot({ path: join(tmpdir(), 'wab230-note-badge.png') })

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((m) => !EXPECTED_NETWORK_NOISE.test(m))).toEqual([])
})
