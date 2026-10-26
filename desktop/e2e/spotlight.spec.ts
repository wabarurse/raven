// Global spotlight (WAB-9): ⌘K and ⌥Space open it; arrows + Enter jump to a
// note or a handwritten note; Escape closes.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

const HNOTE = { id: 'h-spot', title: 'Sketch spot', previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-02T00:00:00Z' }
let app: App
test.beforeAll(async () => {
  app = await launch({ api: ({ method, url }) => {
    if (method !== 'GET') return undefined
    if (url === '/api/hnotes') return [HNOTE]
    if (url === `/api/hnotes/${HNOTE.id}`) return HNOTE
    return undefined
  } })
  await seedNotes(app, [['s1', 'Spot alpha', 'alpha'], ['s2', 'Spot beta', 'beta']])
})
test.afterAll(async () => { await app?.close(); await closeBrowser() })

test('⌘K opens spotlight; arrows + Enter open a note', async () => {
  const { page } = app
  const input = page.getByRole('textbox', { name: 'Search everything' })
  await page.keyboard.press('Meta+k')
  await expect(input).toBeVisible()
  await expect(input).toBeFocused()
  // The panel is solid, not see-through (it needs the workspace palette).
  await expect(page.getByRole('dialog', { name: 'Spotlight' })).toHaveCSS('background-color', 'rgb(30, 30, 30)')
  await input.fill('spot')
  const rows = page.getByRole('dialog', { name: 'Spotlight' }).locator('[data-index]')
  await expect(rows).toHaveCount(3)
  await expect(rows.nth(0)).toHaveAttribute('data-active', 'true')
  await page.keyboard.press('ArrowDown')
  await expect(rows.nth(1)).toHaveAttribute('data-active', 'true')
  const label = (await rows.nth(1).locator('span').first().textContent())!
  await page.keyboard.press('Enter')
  await expect(input).toHaveCount(0)
  await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue(label)
  // ⌘K again toggles closed.
  await page.keyboard.press('Meta+k')
  await expect(input).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(input).toHaveCount(0)
})

test('⌥Space opens spotlight and jumps to a handwritten note', async () => {
  const { page } = app
  const input = page.getByRole('textbox', { name: 'Search everything' })
  await page.keyboard.press('Alt+Space')
  await expect(input).toBeVisible()
  await input.fill('sketch')
  await expect(page.getByRole('dialog', { name: 'Spotlight' }).locator('[data-index]')).toHaveCount(1)
  await expect(page.getByRole('dialog', { name: 'Spotlight' }).locator('[data-index]')).toContainText('Handwritten')
  await page.keyboard.press('Enter')
  await expect(page.getByRole('navigation', { name: 'TwoZero' }).getByRole('button', { name: 'Handwritten' })).toHaveAttribute('aria-current', 'page')
  await expect(page.getByTestId('hnote-title')).toHaveText('Sketch spot')
  // No matches state.
  await page.keyboard.press('Meta+k')
  await input.fill('zzz-nothing')
  await expect(page.getByText('No matches')).toBeVisible()
  await page.keyboard.press('Escape')
  expect(app.errors).toEqual([])
})
