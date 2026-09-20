// The Notes tab and a note on the phone: the shared explorer at phone width
// (tabs, new note, sort, Trash, long-press row actions), and a note
// with back, reading toggle, the formatting bar and one actions sheet.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

/** A steady touch on `selector` (the long-press that opens row actions). */
async function longPress(page: Page, selector: string) {
  await page.locator(selector).first().evaluate(async (row) => {
    const fire = (type: string) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: 100, clientY: 100 }] })
      row.dispatchEvent(event)
    }
    fire('touchstart')
    await new Promise((r) => setTimeout(r, 650))
    fire('touchend')
  })
}

const title = (page: Page) => page.getByRole('textbox', { name: 'Note title', exact: true })

test('create a note from the list, type into it, go back and find it', async () => {
  const { page } = app
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  // Two tabs only; no graph, no floating spotlight.
  await expect(page.getByRole('navigation', { name: 'TwoZero' }).getByRole('button')).toHaveCount(2)
  await expect(page.getByRole('button', { name: 'Open spotlight search' })).toHaveCount(0)
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(title(page)).toHaveValue('new note (1)')
  await title(page).fill('Groceries')
  await title(page).press('Enter')
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.type('Buy oat milk')
  await expect.poll(async () => (await page.evaluate(() => window.sync.db.all<{ title: string; content: string }>('SELECT title, content FROM notes')))).toEqual([{ title: 'Groceries', content: 'Buy oat milk' }])
  // The note's title is only the inline H1 — the header carries back and actions.
  await expect(page.locator('.mobile-header')).not.toContainText('Groceries')
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await page.getByRole('button', { name: 'Search notes', exact: true }).click()
  // Search shows only the search field: no new-note or "⋯" controls.
  await expect(page.getByRole('button', { name: '+ New', exact: true })).toHaveCount(0)
  await expect(page.getByRole('button', { name: 'Change sort order' })).toHaveCount(0)
  // A real search field: iOS shows a Search key and leaves the text alone.
  const search = page.getByRole('searchbox', { name: 'Search notes', exact: true })
  expect(await search.getAttribute('autocapitalize')).toBe('none')
  expect(await search.getAttribute('autocorrect')).toBe('off')
  await search.fill('oat milk')
  await page.locator('.knowledge-file-scroll').getByText('Groceries', { exact: true }).click()
  await expect(title(page)).toHaveValue('Groceries')
  expect(app.errors).toEqual([])
})

test('the formatting bar shows while editing, fits the screen, and applies commands without moving focus', async () => {
  const { page } = app
  await seedNotes(app, [['fmt', 'Toolbar audit', 'Select these words\n\n- parent\n  - child']])
  await page.getByText('Toolbar audit', { exact: true }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  const bar = page.getByRole('toolbar', { name: 'Formatting' })
  await expect(bar).toHaveCount(0)
  // No fold chevrons on the phone.
  await expect(page.locator('.cm-foldGutter')).toHaveCount(0)
  await page.getByRole('button', { name: 'Edit note', exact: true }).click()
  await editor.click()
  await expect(bar).toBeVisible()
  await expect(bar.getByRole('button')).toHaveText(['', '', '', '', '', '', ''])
  expect(await bar.getByRole('button').evaluateAll((buttons) => buttons.map((b) => b.getAttribute('aria-label')))).toEqual(['Undo', 'Redo', 'Heading', 'Bold', 'Checklist', 'Attach file', 'Dismiss keyboard'])
  // Every button is fully on screen (nothing clipped at 390px).
  for (const box of await bar.getByRole('button').evaluateAll((buttons) => buttons.map((b) => b.getBoundingClientRect().right))) expect(box).toBeLessThanOrEqual(390)
  await page.keyboard.press('ControlOrMeta+Home')
  await page.keyboard.press('Shift+End')
  await bar.getByRole('button', { name: 'Bold', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('**Select these words**\n\n- parent\n  - child')
  await expect(editor).toBeFocused()
  await bar.getByRole('button', { name: 'Undo', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('Select these words\n\n- parent\n  - child')
  await bar.getByRole('button', { name: 'Redo', exact: true }).click()
  await bar.getByRole('button', { name: 'Checklist', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('- [ ] **Select these words**\n\n- parent\n  - child')
  // Editing the inline title counts as editing too; Enter ends it.
  await title(page).focus()
  await expect(bar).toBeVisible()
  await title(page).press('Enter')
  await expect(bar).toHaveCount(0)
  // The bar's dismiss button and the header's Done end an editing session.
  await editor.click()
  await bar.getByRole('button', { name: 'Dismiss keyboard', exact: true }).click()
  await expect(bar).toHaveCount(0)
  await expect(editor).not.toBeFocused()
  await editor.click()
  await page.locator('.mobile-header').getByRole('button', { name: 'Dismiss keyboard' }).click()
  await expect(bar).toHaveCount(0)
  // Reading view (the only other mode) is not editable; the header toggle switches back.
  await page.getByRole('button', { name: 'Reading view', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  await editor.click()
  await expect(bar).toHaveCount(0)
  await page.getByRole('button', { name: 'Edit note', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'true')
  expect(app.errors).toEqual([])
})

test('note actions: find, bookmark, export PDF and delete — and restore from Trash', async () => {
  const { page } = app
  await seedNotes(app, [['pdf', 'Printable', '# Heading\n\nLine one\nLine two\n\n[site](https://example.com/page)']])
  await page.getByText('Printable', { exact: true }).click()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'Note actions' })
  // A disabled row explains itself rather than being silently greyed out.
  await expect(sheet.locator('.mobile-row')).toHaveText([
    'Find in note', 'Attach photo or fileSwitch to editing first', 'Bookmark',
    'Make public', 'Open in browserMake the note public first', 'Export PDF', 'Delete',
  ])
  await sheet.getByRole('button', { name: 'Find in note' }).click()
  await expect(page.getByRole('textbox', { name: 'Find in note' })).toBeVisible()
  await page.keyboard.press('Escape')

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'Bookmark', exact: true }).click()
  // (The bookmark flag is stored in the legacy is_pinned column — WAB-233.)
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_pinned: number }>("SELECT is_pinned FROM notes WHERE id = 'pdf'"))[0]?.is_pinned)).toBe(1)

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'Export PDF' }).click()
  await expect.poll(() => app.native.pdfs.length).toBe(1)
  expect(app.native.pdfs[0].fileName).toBe('Printable.pdf')
  expect(app.native.pdfs[0].html).toContain('Line one')
  await expect(page.getByRole('status').filter({ hasText: 'Note exported as PDF' })).toBeVisible()

  // Web links leave the app (the note is already in reading view).
  await page.locator('.cm-content [data-href]').filter({ hasText: 'site' }).click()
  await expect.poll(() => app.native.opened).toEqual(['https://example.com/page'])

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'Delete' }).click()
  await page.getByRole('dialog', { name: 'Delete this note?' }).getByRole('button', { name: 'Delete' }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'pdf'"))[0]?.is_deleted)).toBe(1)
  // Trash is its own entry on the list, not hidden inside a *sort* menu.
  await page.getByRole('button', { name: 'Trash (1)' }).click()
  await page.getByRole('button', { name: 'Restore Printable' }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'pdf'"))[0]?.is_deleted)).toBe(0)
  await page.getByRole('button', { name: 'Back to files' }).click()
  await expect(page.getByText('Printable', { exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('wiki links open the linked note; back returns to the list', async () => {
  const { page } = app
  await seedNotes(app, [['src', 'Source', 'See [[Target]] here'], ['tgt', 'Target', 'Target body']])
  await page.getByText('Source', { exact: true }).click()
  await page.locator('[data-wikilink-target="Target"]').click()
  await expect(title(page)).toHaveValue('Target')
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  expect(app.errors).toEqual([])
})

test('explorer: long-press row actions (bookmark, move), sort, and folders', async () => {
  const { page } = app
  await seedNotes(app, [['a', 'Projects/Alpha', 'A'], ['b', 'Beta', 'B']])
  await expect(page.getByRole('button', { name: 'Projects', exact: false }).first()).toBeVisible()
  // The "…" is not shown on phone rows; a long-press opens the same actions.
  await expect(page.getByRole('button', { name: 'Actions for Beta' })).toHaveCSS('opacity', '0')
  await longPress(page, '.knowledge-file-row:has-text("Beta")')
  await page.getByRole('menuitem', { name: 'Bookmark' }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_pinned: number }>("SELECT is_pinned FROM notes WHERE id = 'b'"))[0]?.is_pinned)).toBe(1)
  // The long-press did not also open the note.
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toBeVisible()
  await longPress(page, '.knowledge-file-row:has-text("Beta")')
  await page.getByRole('menuitem', { name: 'Move to folder…' }).click()
  await page.getByRole('textbox', { name: 'Destination folder' }).fill('Projects')
  await page.getByRole('button', { name: 'Move', exact: true }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ title: string }>("SELECT title FROM notes WHERE id = 'b'"))[0]?.title)).toBe('Projects/Beta')
  // Modified (new to old) is the default; the menu holds only the sorts.
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe(null)
  await page.getByRole('button', { name: 'Change sort order' }).click()
  await expect(page.getByRole('menuitem')).toHaveText(['File name (A to Z)', '✓ Modified time (new to old)', 'Created time (new to old)'])
  await page.getByRole('menuitem', { name: 'Created time (new to old)' }).click()
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe('created')
  expect(app.errors).toEqual([])
})

test('a note is private until published, and only then opens in the browser (WAB-45)', async () => {
  const { page } = app
  await seedNotes(app, [['shared', 'Shareable', 'body']])
  await page.getByText('Shareable', { exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'Note actions' })
  const isPublic = () => page.evaluate(async () => (await window.sync.db.all<{ is_public: number }>("SELECT is_public FROM notes WHERE id = 'shared'"))[0]?.is_public)

  // A seeded note is private, so there is no web page to open.
  await expect.poll(isPublic).toBe(0)
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await expect(sheet.getByRole('button', { name: /Open in browser/ })).toBeDisabled()

  await sheet.getByRole('button', { name: 'Make public', exact: true }).click()
  await expect.poll(isPublic, { timeout: 5_000 }).toBe(1)

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'Open in browser', exact: true }).click()
  await expect.poll(() => app.native.opened).toEqual([`${app.api.url}/share/note/shared`])

  // Un-publishing takes the page away again.
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'Make private', exact: true }).click()
  await expect.poll(isPublic, { timeout: 5_000 }).toBe(0)
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await expect(sheet.getByRole('button', { name: /Open in browser/ })).toBeDisabled()

  expect(app.errors).toEqual([])
})
