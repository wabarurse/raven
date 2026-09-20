// WAB-122 — Cmd/Ctrl+L inserts a task checkbox in the notes editor, and the
// checkbox toggles on click. Port of desktop/e2e/task-checkbox.spec.ts.
// Dropped: the console.error filter (the harness has no Electron main-process console).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('Cmd/Ctrl+L creates a - [ ] checkbox that toggles on click', async () => {
  const { page } = app
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type('buy milk')
  await page.keyboard.press('ControlOrMeta+l')

  await expect.poll(() => editor.evaluate((el) => (el as HTMLElement).innerText)).toContain('buy milk')
  const checkbox = page.locator('input.cm-task-checkbox')
  await expect(checkbox).toHaveCount(1)
  await expect(checkbox).not.toBeChecked()

  await checkbox.click()
  await expect(page.locator('input.cm-task-checkbox')).toBeChecked()
  await page.locator('input.cm-task-checkbox').click()
  await expect(page.locator('input.cm-task-checkbox')).not.toBeChecked()

  const persisted = () => page.evaluate(async () => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE is_deleted = 0')).map((r) => r.content))
  await expect.poll(persisted, { timeout: 5_000 }).toEqual(['- [ ] buy milk'])

  await editor.click()
  await page.keyboard.press('ControlOrMeta+l')
  await expect(page.locator('input.cm-task-checkbox')).toBeChecked()
  await expect.poll(persisted, { timeout: 5_000 }).toEqual(['- [x] buy milk'])

  expect(app.errors).toEqual([])
})
