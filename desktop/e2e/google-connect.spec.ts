// WAB-179 — after "Connect" the Settings page must flip to "Connected as
// <email>" on its own (polling /api/connections until the Google row exists),
// and the `twozero://connected/google` deep link from the OAuth callback page
// must land on Settings with a fresh connections list.
//
// Runs the BUILT app (electron-vite build → out/) with an isolated userData dir.
// /api/connections is intercepted at the Playwright level (page.route), so the
// spec controls exactly when the Google row appears whether or not a real
// backend is listening on :8080; everything else goes to the stub API.
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

const GOOGLE_ROW = {
  id: '11111111-1111-4111-8111-111111111111',
  application: 'google',
  scopes: ['https://www.googleapis.com/auth/calendar', 'https://www.googleapis.com/auth/tasks'],
  displayName: 'wab179@example.com',
  tokenExpiresAt: null,
  createdAt: '2026-09-05T00:00:00Z',
  updatedAt: '2026-09-05T00:00:00Z',
}

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
let pageErrors: string[] = []

// Per-test connections fixture: how many GET /api/connections requests the app
// has made, and whether the Google row is "in the database" yet.
let connectionRequests = 0
let googleConnected = false

test.beforeEach(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  connectionRequests = 0
  googleConnected = false
  pageErrors = []
  userData = mkdtempSync(join(tmpdir(), 'twozero-connect-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, TWOZERO_USER_DATA_DIR: userData },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  await page.route('**/api/connections', async (route) => {
    if (route.request().method() !== 'GET') return route.continue()
    connectionRequests++
    await route.fulfill({
      status: 200,
      contentType: 'application/json',
      body: JSON.stringify({ data: googleConnected ? [GOOGLE_ROW] : [] }),
    })
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterEach(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

async function openSettings(): Promise<void> {
  await page.getByRole('button', { name: 'Settings' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()
}

test('Settings flips to Connected by polling after Connect is clicked', async () => {
  await openSettings()
  await expect(page.getByRole('button', { name: 'Connect', exact: true })).toBeVisible()
  await expect(page.getByText(/Connected as/)).toHaveCount(0)
  const requestsBeforeConnect = connectionRequests
  expect(requestsBeforeConnect).toBeGreaterThanOrEqual(1)

  // The consent flow happens in the system browser; the Google row shows up
  // in /api/connections only after the app has asked a few more times.
  const ROW_APPEARS_AFTER = requestsBeforeConnect + 2
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  const googleStatus = page.getByRole('status').filter({ hasText: 'Waiting for you to finish signing in' })
  await expect(googleStatus).toBeVisible()
  await expect.poll(() => connectionRequests, { timeout: 15_000 }).toBeGreaterThanOrEqual(ROW_APPEARS_AFTER)
  googleConnected = true

  // No manual refresh, no re-mount: the page updates on its own.
  await expect(page.getByText(`Connected as ${GOOGLE_ROW.displayName}`)).toBeVisible({ timeout: 15_000 })
  await expect(page.getByText(`Scopes: ${GOOGLE_ROW.scopes.join(', ')}`)).toBeVisible()
  await expect(page.getByRole('button', { name: 'Disconnect' })).toBeVisible()
  await expect(page.getByRole('button', { name: 'Connect', exact: true })).toHaveCount(0)
  await expect(googleStatus).toHaveCount(0)

  // ...and polling stops once connected: no steady 2s stream of requests.
  const requestsWhenConnected = connectionRequests
  await page.waitForTimeout(6_500)
  expect(connectionRequests - requestsWhenConnected).toBeLessThanOrEqual(1)

  expect(pageErrors).toEqual([])
})

test('the twozero://connected/google deep link lands on Settings showing Connected', async () => {
  // Start somewhere else with a stale (empty) connections list already cached.
  await openSettings()
  await expect(page.getByRole('button', { name: 'Connect', exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'Notes' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toHaveCount(0)
  const requestsBefore = connectionRequests

  // The OAuth callback page did its job server-side; then it redirects the
  // browser to twozero://connected/google, which macOS delivers as `open-url`.
  googleConnected = true
  await app.evaluate(({ app: electronApp }) => {
    electronApp.emit('open-url', { preventDefault: () => {} }, 'twozero://connected/google')
  })

  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()
  await expect(page.getByText(`Connected as ${GOOGLE_ROW.displayName}`)).toBeVisible()
  expect(connectionRequests).toBeGreaterThan(requestsBefore) // the list was refetched, not just re-rendered

  // Windows/Linux deliver the URL as a second instance's argv instead.
  await page.getByRole('button', { name: 'Notes' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toHaveCount(0)
  await app.evaluate(({ app: electronApp }) => {
    electronApp.emit('second-instance', {}, ['twozero', '--allow-file-access', 'twozero://connected/google'], process.cwd())
  })
  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()
  await expect(page.getByText(`Connected as ${GOOGLE_ROW.displayName}`)).toBeVisible()

  // A headless (e2e) run must stay off-screen even when a deep link arrives (WAB-178).
  const visible = await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().map((w) => w.isVisible()))
  expect(visible).toEqual(visible.map(() => false))

  expect(pageErrors).toEqual([])
})
