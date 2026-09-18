// Desktop integrations v1's main process provided: "Copy Image" on an image's
// context menu (decoded pixels → clipboard), web links and Google Connect
// opening in the system browser, and the `twozero://connected/google` deep
// link switching to Settings with a refetched connections list.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, setNoteMode, type App } from './harness'

const PNG = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
const HNOTE = { id: 'hn-native', title: 'Board', previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-01T00:00:00Z' }
type Native = { opened: string[]; copied: number[]; menus: string[][] }
const native = (app: App) => app.page.evaluate(() => (window as unknown as { __native: Native }).__native)

let app: App
test.beforeEach(async () => {
  app = await launch({ api: ({ method, url }) => {
    if (method !== 'GET') return undefined
    if (url === '/api/hnotes') return [HNOTE]
    if (url === `/api/hnotes/${HNOTE.id}`) return HNOTE
    if (url === `/api/hnotes/${HNOTE.id}/pages`) return [{ id: 'pg', hnoteId: HNOTE.id, position: 0, previewUrl: PNG, drawingUrl: null, backgroundUrl: null, template: 'blank', images: [], createdAt: HNOTE.createdAt, updatedAt: HNOTE.updatedAt }]
    return undefined
  } })
})
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('right-clicking an image offers Copy Image, which copies PNG bytes', async () => {
  const { page } = app
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await page.getByText('Board').click()
  const image = page.getByRole('img', { name: 'Page 1' })
  await expect(image).toBeVisible()
  await expect.poll(() => image.evaluate((img: HTMLImageElement) => img.complete && img.naturalWidth)).toBe(1)
  await image.click({ button: 'right' })
  await expect.poll(async () => (await native(app)).menus).toEqual([['Copy Image']])
  await page.evaluate(() => (window as unknown as { __menuItems: { action: () => void }[] }).__menuItems[0].action())
  await expect.poll(async () => (await native(app)).copied.length).toBe(1)
  expect((await native(app)).copied[0]).toBeGreaterThan(8)
  // A right-click elsewhere shows no custom menu.
  await page.getByTestId('hnote-title').click({ button: 'right' })
  expect((await native(app)).menus).toHaveLength(1)
  expect(app.errors).toEqual([])
})

test('web links and Google Connect open in the system browser', async () => {
  const { page } = app
  await seedNotes(app, [['web', 'Web link', 'See [x](https://example.com) now.']])
  await page.getByRole('complementary', { name: 'Note files' }).getByText('Web link', { exact: true }).click()
  await setNoteMode(page, 'reading')
  await page.locator('.notes-editor .cm-content').getByText('x', { exact: true }).click()
  await expect.poll(async () => (await native(app)).opened).toEqual(['https://example.com'])

  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('button', { name: 'Connect', exact: true }).click()
  await expect.poll(async () => (await native(app)).opened).toEqual(['https://example.com', `${app.api.url}/api/connections/google/start`])
  expect(app.errors).toEqual([])
})

test('the connected deep link switches to Settings and refetches connections', async () => {
  const { page } = app
  const requests = () => app.api.calls.filter((c) => c.method === 'GET' && c.url === '/api/connections').length
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await expect.poll(requests).toBe(1)
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await page.evaluate(() => (window as unknown as { __emitDeepLink: (l: unknown) => void }).__emitDeepLink({ kind: 'connected', application: 'google' }))
  await expect(page.getByRole('navigation', { name: 'TwoZero' }).getByRole('button', { name: 'Settings' })).toHaveAttribute('aria-current', 'page')
  await expect.poll(requests).toBe(2)
  expect(app.errors).toEqual([])
})
