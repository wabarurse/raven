// Interface zoom: ⌘= / ⌘- step the whole app (one CSS zoom on <html>), ⌘0
// resets, the level survives a reload, and the editor still edits at a zoom.
// Also the desktop defaults: 14px body text, 22px title (smaller than v1's).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const zoom = (app: App) => app.page.evaluate(() => document.documentElement.style.getPropertyValue('--ui-zoom') || '1')
const saved = (app: App) => app.page.evaluate(() => localStorage.getItem('twozero.uiZoom'))
const fontPx = (app: App, selector: string) => app.page.evaluate((s) => parseFloat(getComputedStyle(document.querySelector(s)!).fontSize), selector)

test('smaller defaults; ⌘= / ⌘- / ⌘0 zoom the interface and the level persists', async () => {
  const { page } = app
  await seedNotes(app, [['z1', 'TZ Zoom', 'Body text.']])
  await page.getByText('TZ Zoom', { exact: true }).first().click()
  const editor = page.locator('.notes-editor .cm-content').first()
  await expect(editor).toContainText('Body text.')
  expect(await fontPx(app, '.notes-editor .cm-content')).toBe(14)
  expect(await fontPx(app, '.knowledge-note-title')).toBe(22)

  // The status bar is a fixed 24px tall: its on-screen box is the zoom made visible.
  const status = page.locator('.knowledge-status').first()
  const statusHeight = async () => (await status.boundingBox())!.height
  expect(await statusHeight()).toBeCloseTo(24, 0)

  await page.keyboard.press('Meta+=')
  await expect.poll(() => zoom(app)).toBe('1.1')
  await expect.poll(statusHeight).toBeCloseTo(24 * 1.1, 0)
  await page.keyboard.press('Meta+=')
  await expect.poll(() => zoom(app)).toBe('1.25')
  for (let i = 0; i < 3; i++) await page.keyboard.press('Meta+-')
  await expect.poll(() => zoom(app)).toBe('0.9')
  await expect.poll(statusHeight).toBeCloseTo(24 * 0.9, 0)
  expect(await saved(app)).toBe('0.9')

  // Editing at a zoom: CodeMirror's hit-testing follows the scaled layout.
  await editor.click()
  await page.keyboard.press('Meta+ArrowDown')
  await page.keyboard.type(' Zoomed.')
  await expect.poll(() => noteContent(app, 'z1')).toContain('Body text. Zoomed.')

  await app.reload()
  expect(await zoom(app)).toBe('0.9')
  await expect.poll(statusHeight).toBeCloseTo(24 * 0.9, 0)

  await page.keyboard.press('Meta+0')
  await expect.poll(() => zoom(app)).toBe('1')
  await expect.poll(statusHeight).toBeCloseTo(24, 0)
  expect(await saved(app)).toBeNull()
  // ⌘K is still spotlight, not a zoom key.
  await page.keyboard.press('Meta+k')
  await expect(page.getByRole('dialog', { name: 'Spotlight' })).toBeVisible()
  expect(app.errors).toEqual([])
})
