// The shared api token on the phone: stored per device (the settings sheet
// behind the gear in a list footer), sent on every request to our API — the
// notes pull and the handwritten hydrate alike — absent when none is stored,
// and a 401 reads as "api token rejected" until the right token is saved.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, reject, type App } from './harness'

const TOKEN = 'e2e-mobile-token'
let app: App
test.afterEach(async () => { await app?.close() })
test.afterAll(closeBrowser)

const apiCalls = () => app.api.calls.filter((c) => c.url.startsWith('/api/'))

test('a stored api token is sent with every API request (notes and handwritten)', async () => {
  app = await launch({ apiToken: TOKEN })
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  await expect.poll(() => apiCalls().some((c) => c.url.startsWith('/api/sync/pull'))).toBe(true)
  await expect.poll(() => apiCalls().some((c) => c.url === '/api/hnotes/sync/snapshot')).toBe(true)
  expect(apiCalls().map((c) => [c.url.split('?')[0], c.authorization])).toEqual(apiCalls().map((c) => [c.url.split('?')[0], `Bearer ${TOKEN}`]))
  await page.getByRole('button', { name: 'settings', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'settings' })
  await expect(sheet.getByText('a token is stored on this phone')).toBeVisible()
  await expect(sheet.getByLabel('api token')).toHaveValue(TOKEN)
  expect(app.errors).toEqual([])
})

test('without a token nothing is sent; a 401 reads as "api token rejected" until the token is saved', async () => {
  app = await launch({ api: ({ authorization }) => (authorization === `Bearer ${TOKEN}` ? undefined : reject(401)) })
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  await expect.poll(() => apiCalls().some((c) => c.url.startsWith('/api/sync/pull'))).toBe(true)
  expect(apiCalls().every((c) => c.authorization === undefined)).toBe(true)
  const status = page.locator('.knowledge-sync [role=status]').first()
  await expect(status).toHaveText('api token rejected · check settings')

  await page.getByRole('button', { name: 'settings', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'settings' })
  await expect(sheet.getByText('no token stored on this phone')).toBeVisible()
  const before = apiCalls().length
  await sheet.getByLabel('api token').fill(TOKEN)
  await sheet.getByRole('button', { name: 'save token', exact: true }).click()
  // Saving syncs at once; a phone that has never synced shows the first-run
  // screen for that pull (which unmounts the sheet), then the list again.
  await expect(page.locator('.knowledge-sync [role=status]').first()).toHaveText(/^synced/)
  if (await sheet.count()) await sheet.getByRole('button', { name: 'done' }).click()
  const after = apiCalls().slice(before)
  expect(after.some((c) => c.url.startsWith('/api/sync/pull'))).toBe(true)
  expect(after.every((c) => c.authorization === `Bearer ${TOKEN}`)).toBe(true)
  // Per device: a relaunch sends it from the first request.
  await app.reload()
  await page.getByRole('button', { name: '+ new', exact: true }).waitFor()
  await expect(page.locator('.knowledge-sync [role=status]').first()).toHaveText(/^synced/)
  expect(app.errors).toEqual([])
})
