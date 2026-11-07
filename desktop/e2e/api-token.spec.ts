// The shared api token (server env RAVEN_API_TOKEN): a token stored in
// Settings rides on every request to our API as `Authorization: Bearer …`, a
// device without one keeps working against an open server, and a 401 reads
// as "api token rejected" (a Settings problem) rather than a generic failure —
// recovering without a restart once the right token is saved.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, reject, type App } from './harness'

const TOKEN = 'e2e-desktop-token'
let app: App
test.afterEach(async () => { await app?.close() })
test.afterAll(closeBrowser)

const apiCalls = () => app.api.calls.filter((c) => c.url.startsWith('/api/'))
// Settings opens on "connections"; the api token sits in the "server" section.
async function openServerSettings(page: App['page']) {
  await page.getByRole('button', { name: 'settings', exact: true }).click()
  await page.getByLabel('settings sections').getByRole('button', { name: 'server', exact: true }).click()
}

test('a stored api token is sent with every API request', async () => {
  app = await launch({ apiToken: TOKEN })
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  // The startup pull and the connections query (Settings) both carry the header.
  await expect.poll(() => apiCalls().some((c) => c.url.startsWith('/api/sync/pull'))).toBe(true)
  await openServerSettings(page)
  await expect(page.getByText('a token is stored on this device')).toBeVisible()
  await expect(page.getByLabel('api token')).toHaveValue(TOKEN)
  await expect.poll(() => apiCalls().some((c) => c.url === '/api/connections')).toBe(true)
  expect(apiCalls().length).toBeGreaterThan(0)
  expect(apiCalls().map((c) => [c.url.split('?')[0], c.authorization])).toEqual(apiCalls().map((c) => [c.url.split('?')[0], `Bearer ${TOKEN}`]))
  expect(app.errors).toEqual([])
})

test('without a token nothing is sent and an open server syncs as before', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  await expect.poll(() => apiCalls().some((c) => c.url.startsWith('/api/sync/pull'))).toBe(true)
  expect(apiCalls().every((c) => c.authorization === undefined)).toBe(true)
  await expect(page.locator('.knowledge-sync [role=status]').first()).toHaveText(/^synced/)
  await openServerSettings(page)
  await expect(page.getByText('no token stored on this device')).toBeVisible()
  await expect(page.getByLabel('api token')).toHaveValue('')
  expect(app.errors).toEqual([])
})

test('a 401 reads as "api token rejected", and saving the right token in Settings recovers the sync', async () => {
  // The real server's answer when RAVEN_API_TOKEN is set and ours is missing or wrong.
  app = await launch({ api: ({ authorization }) => (authorization === `Bearer ${TOKEN}` ? undefined : reject(401)) })
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  const status = page.locator('.knowledge-sync [role=status]').first()
  await expect(status).toHaveText('api token rejected · check settings')

  await openServerSettings(page)
  await page.getByLabel('api token').fill(TOKEN)
  await page.getByRole('button', { name: 'save token', exact: true }).click()
  await expect(page.getByText('api token saved — it is sent with every sync from now on.')).toBeVisible()
  await expect(page.getByText('a token is stored on this device')).toBeVisible()
  // "test connection" proves the typed token against the sync API, without a reload.
  await page.getByRole('button', { name: 'test connection', exact: true }).click()
  await expect(page.getByText('connected — the server accepted the api token.')).toBeVisible()

  const before = apiCalls().length
  await page.getByRole('button', { name: 'sync now', exact: true }).first().click()
  await expect(page.locator('.knowledge-sync [role=status]').first()).toHaveText(/^synced/)
  const after = apiCalls().slice(before)
  expect(after.length).toBeGreaterThan(0)
  expect(after.every((c) => c.authorization === `Bearer ${TOKEN}`)).toBe(true)
  // The token is per device: it survives a restart and the first pull already carries it.
  await app.reload()
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  await expect(page.locator('.knowledge-sync [role=status]').first()).toHaveText(/^synced/)
  expect(app.errors).toEqual([])
})
