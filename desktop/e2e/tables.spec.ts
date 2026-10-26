// Obsidian-style tables in live preview: the table renders as a table with no
// toolbar under it; a cell shows its source while focused and renders again
// on blur; Tab/Enter walk the cells and add a row at the end; the row/column
// operations are the native right-click menu (recorded by the harness).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, setNoteMode, type App } from './harness'

const TABLE = '| Name | Value |\n| --- | --- |\n| **bold** | plain |'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const menuItems = (app: App) => app.page.evaluate(() => ((window as unknown as { __menuItems: { text: string; enabled?: boolean }[] | null }).__menuItems ?? []).map((i) => i.text + (i.enabled === false ? ' (off)' : '')))
const runMenuItem = (app: App, text: string) => app.page.evaluate((text) => (window as unknown as { __menuItems: { text: string; action: () => void }[] }).__menuItems.find((i) => i.text === text)!.action(), text)

test('a table is edited in place: no toolbar, source in the focused cell, Tab/Enter walk cells, the right-click menu edits rows and columns', async () => {
  const { page } = app
  await seedNotes(app, [['tbl', 'TZ Table', `intro\n\n${TABLE}\n\noutro`]])
  await page.getByText('TZ Table', { exact: true }).first().click()
  const widget = page.locator('.notes-table-widget')
  await expect(widget).toBeVisible()
  await expect(widget.locator('.notes-table-tools, button')).toHaveCount(0)
  await expect(widget.locator('[data-cell="1:0"] strong')).toHaveText('bold')

  // Click a cell: it shows its markdown source and edits in place.
  const plain = widget.locator('[data-cell="1:1"]')
  await plain.click()
  await expect(plain).toHaveAttribute('contenteditable', 'true')
  await expect(plain).toBeFocused()
  await page.keyboard.press('End')
  await page.keyboard.type(' text')
  // Tab on the last cell writes the edit, adds a row and lands in it.
  await page.keyboard.press('Tab')
  await expect(widget.locator('[data-cell="2:0"]')).toBeFocused()
  await expect(widget.locator('[data-cell="1:1"]')).not.toHaveAttribute('contenteditable', 'true')
  await page.keyboard.type('added')
  await page.keyboard.press('Escape')
  await expect(widget.locator('[data-cell="2:0"]')).not.toBeFocused()
  await expect.poll(() => noteContent(app, 'tbl')).toBe('intro\n\n| Name | Value |\n| --- | --- |\n| **bold** | plain text |\n| added |  |\n\noutro')

  // The focused cell shows source; Enter moves down a row; Shift-Tab moves back.
  const bold = widget.locator('[data-cell="1:0"]')
  await bold.click()
  await expect(bold).toHaveText('**bold**')
  await page.keyboard.press('Enter')
  await expect(widget.locator('[data-cell="2:0"]')).toBeFocused()
  await page.keyboard.press('Shift+Tab')
  await expect(widget.locator('[data-cell="1:1"]')).toBeFocused()
  await page.keyboard.press('Escape')
  await expect(bold.locator('strong')).toHaveText('bold')

  // Right-click a header cell: the native menu (through the Bridge) carries the row/column operations.
  await widget.locator('[data-cell="0:1"]').click({ button: 'right' })
  await expect.poll(() => menuItems(app)).toEqual([
    'Insert row above (off)', 'insert row below', 'Delete row (off)', 'Move row up (off)', 'Move row down (off)',
    'insert column left', 'insert column right', 'delete column', 'move column left', 'Move column right (off)',
    'Align left (off)', 'align center', 'align right',
  ])
  await runMenuItem(app, 'insert column right')
  await expect(widget.locator('th')).toHaveCount(3)
  await expect.poll(() => noteContent(app, 'tbl')).toBe('intro\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | plain text |  |\n| added |  |  |\n\noutro')
  await widget.locator('[data-cell="2:0"]').click({ button: 'right' })
  await expect.poll(() => menuItems(app)).toContain('delete row')
  await runMenuItem(app, 'delete row')
  await expect(widget.locator('tr')).toHaveCount(2)
  await widget.locator('[data-cell="1:1"]').click({ button: 'right' })
  await expect.poll(() => menuItems(app)).toContain('align right')
  await runMenuItem(app, 'align right')
  await expect.poll(() => noteContent(app, 'tbl')).toBe('intro\n\n| Name | Value |  |\n| --- | ---: | --- |\n| **bold** | plain text |  |\n\noutro')
  await expect(widget.locator('[data-cell="1:1"]')).toHaveCSS('text-align', 'right')

  // Reading view renders the same table read-only; source mode shows the markdown.
  await setNoteMode(page, 'reading')
  await expect(page.locator('.notes-table-widget')).toHaveCount(0)
  await expect(page.locator('.cm-table-widget td').first()).toHaveText('bold')
  await setNoteMode(page, 'source')
  await expect(page.locator('.notes-editor .cm-content').first()).toContainText('| --- | ---: | --- |')
  await setNoteMode(page, 'live preview')
  await expect(page.locator('.notes-table-widget th')).toHaveCount(3)

  expect(app.errors).toEqual([])
})
