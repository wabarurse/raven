// The shared api token (server env RAVEN_API_TOKEN): a token stored in
// Settings rides on every request to our API as `Authorization: Bearer …`, a
// device without one keeps working against an open server, and a 401 reads
// as "api token rejected" (a Settings problem) rather than a generic failure —
// recovering without a restart once the right token is saved.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, raw, reject, type App } from './harness'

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

// The server hands the Handwritten pane its page previews as URLs on our API
// (`/api/hnotes/{id}/pages/{pid}/blobs/preview?v=…`), which the token guard
// covers. An <img src> cannot send the header, so the pane fetches the image
// with it and shows an object URL; a device without a token fetches plainly.
const HNOTE = { id: 'hn-a', title: 'Whiteboard', previewUrl: null, isPinned: false, layout: 'pages', createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-03T00:00:00Z' }
const PREVIEW_PATH = `/api/hnotes/${HNOTE.id}/pages/p1/blobs/preview?v=2026-09-03`
const PREVIEW_SVG = Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="612" height="792"><rect width="612" height="792" fill="#e1ece4"/><text x="48" y="85" font-size="30">preview</text></svg>')
async function launchWithPreview(apiToken: string | undefined, guard: 'all' | 'preview' | 'none') {
  let origin = ''
  app = await launch({
    apiToken,
    api: ({ method, url, authorization }) => {
      if ((guard === 'all' || (guard === 'preview' && url.startsWith(PREVIEW_PATH))) && authorization !== `Bearer ${TOKEN}`) return reject(401)
      if (method !== 'GET') return undefined
      if (url === '/api/hnotes') return [HNOTE]
      if (url === `/api/hnotes/${HNOTE.id}`) return HNOTE
      if (url === `/api/hnotes/${HNOTE.id}/pages`) return [{ id: 'p1', hnoteId: HNOTE.id, position: 0, previewUrl: origin + PREVIEW_PATH, drawingUrl: null, backgroundUrl: null, template: 'blank', images: [], createdAt: HNOTE.createdAt, updatedAt: HNOTE.updatedAt }]
      if (url.startsWith(PREVIEW_PATH)) return raw(PREVIEW_SVG, 'image/svg+xml')
      return undefined
    },
  })
  origin = app.api.url
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await page.getByRole('complementary', { name: 'handwritten notes' }).getByText('Whiteboard').click()
  return page
}
const previewCalls = () => app.api.calls.filter((c) => c.url.startsWith(PREVIEW_PATH))

test('a handwritten page preview on the API is fetched with the stored token and renders', async () => {
  const page = await launchWithPreview(TOKEN, 'all')
  const image = page.getByRole('img', { name: 'page 1' })
  await expect(image).toBeVisible()
  // It really rendered (bytes decoded), from an object URL, not the API URL an <img> could not authenticate.
  await expect.poll(() => image.evaluate((el) => (el as HTMLImageElement).naturalWidth)).toBe(612)
  await expect(image).toHaveAttribute('src', /^blob:/)
  expect(previewCalls().length).toBe(1)
  expect(previewCalls()[0].authorization).toBe(`Bearer ${TOKEN}`)
  // The retry after a failure is a fresh, still-authenticated request.
  await image.dispatchEvent('error')
  await page.getByRole('button', { name: 'retry page 1' }).click()
  await expect(page.getByRole('img', { name: 'page 1' })).toBeVisible()
  await expect.poll(() => previewCalls().length).toBe(2)
  expect(previewCalls()[1].url).toContain('retry=1')
  expect(previewCalls()[1].authorization).toBe(`Bearer ${TOKEN}`)
  expect(app.errors).toEqual([])
})

test('without a token the preview is fetched plainly and still renders against an open server', async () => {
  const page = await launchWithPreview(undefined, 'none')
  const image = page.getByRole('img', { name: 'page 1' })
  await expect(image).toBeVisible()
  await expect.poll(() => image.evaluate((el) => (el as HTMLImageElement).naturalWidth)).toBe(612)
  expect(previewCalls().length).toBe(1)
  expect(previewCalls()[0].authorization).toBeUndefined()
  expect(app.errors).toEqual([])
})

test('a preview the server rejects (401) shows the retry placeholder, not a broken image', async () => {
  const page = await launchWithPreview(undefined, 'preview')
  await expect(page.getByText('page 1 — preview could not load')).toBeVisible()
  await expect(page.getByRole('button', { name: 'retry page 1' })).toBeVisible()
  expect(previewCalls().length).toBe(1)
})
