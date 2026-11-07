// WAB-179: after "connect" Settings flips to connected on its own
// (polling /api/connections until the Google row exists), and the
// `twozero://connected/google` deep link lands on Settings with a fresh list.
// The deep link is delivered through the harness bridge (`__emitDeepLink`);
// the native open-url / second-instance plumbing is covered by cargo tests
// (src-tauri deep_link.rs).
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, GOOGLE_CONSENT_URL, launch, type App } from './harness'

const GOOGLE_ROW = {
  id: '11111111-1111-4111-8111-111111111111',
  application: 'google',
  scopes: ['https://www.googleapis.com/auth/calendar', 'https://www.googleapis.com/auth/tasks'],
  displayName: 'wab179@example.com',
  tokenExpiresAt: null,
  workspace: null,
  createdAt: '2026-09-05T00:00:00Z',
  updatedAt: '2026-09-05T00:00:00Z',
}

let app: App
let page: Page
let googleConnected = false
const connectionRequests = () => app.api.calls.filter((c) => c.method === 'GET' && c.url === '/api/connections').length

test.beforeEach(async () => {
  googleConnected = false
  app = await launch({ api: ({ method, url }) => (method === 'GET' && url === '/api/connections' ? (googleConnected ? [GOOGLE_ROW] : []) : undefined) })
  page = app.page
})
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

async function openSettings(): Promise<void> {
  await page.getByRole('button', { name: 'settings', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'settings' })).toBeVisible()
}

test('Settings flips to Connected by polling after Connect is clicked', async () => {
  await openSettings()
  await expect(page.getByRole('button', { name: 'connect', exact: true })).toBeVisible()
  await expect(page.getByText(/connected as/i)).toHaveCount(0)
  await expect.poll(connectionRequests).toBeGreaterThanOrEqual(1)
  const requestsBeforeConnect = connectionRequests()

  const ROW_APPEARS_AFTER = requestsBeforeConnect + 2
  await page.getByRole('button', { name: 'connect', exact: true }).click()
  // Connect fetches the consent URL (with the api token) and opens it in the system browser.
  await expect.poll(() => page.evaluate(() => (window as unknown as { __native: { opened: string[] } }).__native.opened)).toEqual([GOOGLE_CONSENT_URL])
  const googleStatus = page.getByRole('status').filter({ hasText: 'waiting for you to finish signing in' })
  await expect(googleStatus).toBeVisible()
  await expect.poll(connectionRequests, { timeout: 15_000 }).toBeGreaterThanOrEqual(ROW_APPEARS_AFTER)
  googleConnected = true

  await expect(page.getByText(/connected as/i)).toBeVisible({ timeout: 15_000 })
  await expect(page.getByText('connected as ' + GOOGLE_ROW.displayName, { exact: true })).toBeVisible()
  await expect(page.getByText('scopes: ' + GOOGLE_ROW.scopes.join(', '), { exact: true })).toBeVisible()
  await expect(page.getByRole('button', { name: 'disconnect' })).toBeVisible()
  await expect(page.getByRole('button', { name: 'connect', exact: true })).toHaveCount(0)
  await expect(googleStatus).toHaveCount(0)

  // Polling stops once connected.
  const requestsWhenConnected = connectionRequests()
  await page.waitForTimeout(6_500)
  expect(connectionRequests() - requestsWhenConnected).toBeLessThanOrEqual(1)
  expect(app.errors).toEqual([])
})

test('the twozero://connected/google deep link lands on Settings showing Connected', async () => {
  await openSettings()
  await expect(page.getByRole('button', { name: 'connect', exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'notes', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'settings' })).toHaveCount(0)
  const requestsBefore = connectionRequests()

  googleConnected = true
  await page.evaluate(() => (window as unknown as { __emitDeepLink: (l: unknown) => void }).__emitDeepLink({ kind: 'connected', application: 'google' }))
  await expect(page.getByRole('heading', { name: 'settings' })).toBeVisible()
  await expect(page.getByText('connected as ' + GOOGLE_ROW.displayName, { exact: true })).toBeVisible()
  expect(connectionRequests()).toBeGreaterThan(requestsBefore) // refetched, not just re-rendered

  // Unrecognised links are ignored.
  await page.getByRole('button', { name: 'notes', exact: true }).click()
  await page.evaluate(() => (window as unknown as { __emitDeepLink: (l: unknown) => void }).__emitDeepLink({ kind: 'other' }))
  await expect(page.getByRole('heading', { name: 'settings' })).toHaveCount(0)
  expect(app.errors).toEqual([])
})
