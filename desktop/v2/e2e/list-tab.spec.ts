// WAB-44: Tab on a markdown bullet nests it, Shift-Tab un-nests it, and focus
// never leaves the editor. WAB-227: a tab is four spaces. Port of
// desktop/e2e/list-tab.spec.ts. Dropped: the console.error filter (Electron-only).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('Tab nests a bullet, Shift-Tab un-nests it, focus stays in the editor', async () => {
  const { page } = app
  const editorLines = () => page.evaluate(() => Array.from(document.querySelectorAll('.notes-editor .cm-content .cm-line')).map((l) => l.textContent ?? ''))
  const focusIsInsideEditor = () => page.evaluate(() => !!document.activeElement?.closest('.cm-content'))
  const savedNoteContent = (tok: string) => page.evaluate(async (t) => {
    const rows = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?', [`%${t}%`])
    return rows.length === 1 ? rows[0].content : null
  }, tok)

  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  await expect(editor).toBeVisible()
  await editor.click()

  await page.keyboard.type('plain')
  await page.keyboard.press('Home')
  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual(['    plain'])
  expect(await focusIsInsideEditor()).toBe(true)

  const item = `item-${Date.now().toString(36)}`
  await page.keyboard.press('ControlOrMeta+A')
  await page.keyboard.type(`- ${item}`)
  expect(await editorLines()).toEqual([`- ${item}`])

  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])
  expect(await focusIsInsideEditor()).toBe(true)
  await page.keyboard.press('Shift+Tab')
  expect(await editorLines()).toEqual([`- ${item}`])
  expect(await focusIsInsideEditor()).toBe(true)
  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])
  await page.keyboard.press('Tab')
  expect(await editorLines()).toEqual([`        - ${item}`])
  await page.keyboard.press('Shift+Tab')
  expect(await editorLines()).toEqual([`    - ${item}`])

  await expect.poll(() => savedNoteContent(item), { timeout: 15_000 }).toBe(`    - ${item}`)
  expect(app.errors).toEqual([])
})
