// Reading view is for reading AND copying: dragging across text must select it
// and the selection must be painted (strata-editor's read-mode theme makes
// `::selection` transparent, which looked like "can't highlight").
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, setNoteMode, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('dragging across text in reading view shows the selection', async () => {
  const { page } = app
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(String(error)))
  await seedNotes(app, [['read-select', 'TZ Read Select', 'Highlight this sentence while reading.\n\nSecond paragraph.']])
  await page.getByText('TZ Read Select', { exact: true }).first().click()
  const editor = page.locator('.notes-editor .cm-content').first()
  await setNoteMode(page, 'reading')
  await expect(editor).toHaveAttribute('contenteditable', 'false')

  const line = editor.locator('.cm-line', { hasText: 'Highlight this sentence' })
  const box = (await line.boundingBox())!
  const clip = { x: box.x, y: box.y, width: box.width, height: box.height }
  const before = await page.screenshot({ clip })
  await page.mouse.move(box.x + 2, box.y + box.height / 2)
  await page.mouse.down()
  await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 8 })
  await page.mouse.up()

  await expect.poll(() => page.evaluate(() => window.getSelection()?.toString().trim())).toBe('Highlight this sentence while reading.')
  await expect.poll(() => line.evaluate((element) => getComputedStyle(element, '::selection').backgroundColor)).not.toMatch(/transparent|rgba\(0, 0, 0, 0\)/)
  expect((await page.screenshot({ clip })).equals(before)).toBe(false)
  expect(errors).toEqual([])
})
