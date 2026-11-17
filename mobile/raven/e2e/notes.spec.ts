// The Notes tab and a note on the phone: the shared explorer at phone width
// (tabs, new note, sort, Trash, long-press row actions), and a note
// with back, reading toggle, the formatting bar and one actions sheet.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

/** How a row paints: at rest, mid-hold and after the finger lifts. */
type Paint = { background: string; animation: string; transform: string; classes: string }

/** A steady touch on `selector` (the long-press that opens row actions); returns how the row painted along the way. */
async function longPress(page: Page, selector: string): Promise<{ rest: Paint; held: Paint }> {
  return page.locator(selector).first().evaluate(async (row) => {
    const fire = (type: string) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: 100, clientY: 100 }] })
      row.dispatchEvent(event)
    }
    const paint = () => {
      const css = getComputedStyle(row)
      return { background: css.backgroundColor, animation: css.animationName, transform: css.transform, classes: row.className }
    }
    const rest = paint()
    fire('touchstart')
    await new Promise((r) => setTimeout(r, 300))
    const held = paint()
    await new Promise((r) => setTimeout(r, 350))
    fire('touchend')
    return { rest, held }
  })
}

const title = (page: Page) => page.getByRole('textbox', { name: 'note title', exact: true })

test('create a note from the list, type into it, go back and find it', async () => {
  const { page } = app
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  // Two tabs only; no graph, no floating spotlight.
  await expect(page.getByRole('navigation', { name: 'raven' }).getByRole('button')).toHaveCount(2)
  await expect(page.getByRole('button', { name: 'Open spotlight search' })).toHaveCount(0)
  await page.getByRole('button', { name: '+ new', exact: true }).click()
  await expect(title(page)).toHaveValue('new note (1)')
  await title(page).fill('Groceries')
  await title(page).press('Enter')
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.type('Buy oat milk')
  await expect.poll(async () => (await page.evaluate(() => window.sync.db.all<{ title: string; content: string }>('SELECT title, content FROM notes')))).toEqual([{ title: 'Groceries', content: 'Buy oat milk' }])
  // The note's title is only the inline H1 — the header carries back and actions.
  await expect(page.locator('.mobile-header')).not.toContainText('Groceries')
  await page.getByRole('button', { name: 'back to notes' }).click()
  await page.getByRole('button', { name: 'search notes', exact: true }).click()
  // Search shows only the search field: no new-note or "⋯" controls.
  await expect(page.getByRole('button', { name: '+ new', exact: true })).toHaveCount(0)
  await expect(page.getByRole('button', { name: 'change sort order' })).toHaveCount(0)
  // A real search field: iOS shows a Search key and leaves the text alone.
  const search = page.getByRole('searchbox', { name: 'search notes', exact: true })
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
  const bar = page.getByRole('toolbar', { name: 'formatting' })
  await expect(bar).toHaveCount(0)
  // No fold chevrons on the phone.
  await expect(page.locator('.cm-foldGutter')).toHaveCount(0)
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await editor.click()
  await expect(bar).toBeVisible()
  await expect(bar.getByRole('button')).toHaveText(['', '', '', '', '', '', ''])
  expect(await bar.getByRole('button').evaluateAll((buttons) => buttons.map((b) => b.getAttribute('aria-label')))).toEqual(['undo', 'redo', 'heading', 'bold', 'checklist', 'attach file', 'dismiss keyboard'])
  // Every button is fully on screen (nothing clipped at 390px).
  for (const box of await bar.getByRole('button').evaluateAll((buttons) => buttons.map((b) => b.getBoundingClientRect().right))) expect(box).toBeLessThanOrEqual(390)
  await page.keyboard.press('ControlOrMeta+Home')
  await page.keyboard.press('Shift+End')
  await bar.getByRole('button', { name: 'bold', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('**Select these words**\n\n- parent\n  - child')
  await expect(editor).toBeFocused()
  await bar.getByRole('button', { name: 'undo', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('Select these words\n\n- parent\n  - child')
  await bar.getByRole('button', { name: 'redo', exact: true }).click()
  await bar.getByRole('button', { name: 'checklist', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('- [ ] **Select these words**\n\n- parent\n  - child')
  // Editing the inline title counts as editing too; Enter ends it.
  await title(page).focus()
  await expect(bar).toBeVisible()
  await title(page).press('Enter')
  await expect(bar).toHaveCount(0)
  // The bar's dismiss button and the header's Done end an editing session.
  await editor.click()
  await bar.getByRole('button', { name: 'dismiss keyboard', exact: true }).click()
  await expect(bar).toHaveCount(0)
  await expect(editor).not.toBeFocused()
  await editor.click()
  await page.locator('.mobile-header').getByRole('button', { name: 'dismiss keyboard' }).click()
  await expect(bar).toHaveCount(0)
  // Reading view (the only other mode) is not editable; the header toggle switches back.
  await page.getByRole('button', { name: 'reading view', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  await editor.click()
  await expect(bar).toHaveCount(0)
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'true')
  expect(app.errors).toEqual([])
})

/** `count` quick taps (touchstart + touchend) on `selector`, 80ms apart. */
async function tapTimes(page: Page, selector: string, count: number) {
  await page.locator(selector).first().evaluate(async (node, times) => {
    const fire = (type: string) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: 100, clientY: 100 }] })
      node.dispatchEvent(event)
    }
    for (let i = 0; i < times; i++) {
      fire('touchstart')
      await new Promise((r) => setTimeout(r, 40))
      fire('touchend')
      await new Promise((r) => setTimeout(r, 80))
    }
  }, count)
}

test('double-tap a note in reading view to edit it (a single tap, a link or a checkbox does not)', async () => {
  const { page } = app
  await seedNotes(app, [['dt', 'Double tap', 'Plain paragraph words\n\n- [ ] DTTOKEN task\n\n[site](https://example.com/page)']])
  await page.getByText('Double tap', { exact: true }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  const paragraph = '.notes-editor .cm-line:has-text("Plain paragraph words")'
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  await expect(page.getByRole('button', { name: 'edit note', exact: true })).toBeVisible()

  // One tap (the same gesture that opens links and scrolls) stays in reading view.
  await tapTimes(page, paragraph, 1)
  await page.waitForTimeout(450)
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  // Double tap on a link or checkbox is theirs, not the screen's.
  await tapTimes(page, '.cm-content [data-href]', 2)
  await tapTimes(page, '.cm-task-checkbox', 2)
  await page.waitForTimeout(450)
  await expect(editor).toHaveAttribute('contenteditable', 'false')

  // Double tap on the text: edit mode, and the header toggle now offers reading view.
  await tapTimes(page, paragraph, 2)
  await expect(editor).toHaveAttribute('contenteditable', 'true')
  await expect(page.getByRole('button', { name: 'reading view', exact: true })).toBeVisible()

  // In edit mode a double tap is the system's select-a-word: it never flips back.
  await tapTimes(page, paragraph, 2)
  await page.waitForTimeout(450)
  await expect(editor).toHaveAttribute('contenteditable', 'true')
  // The double tap only changed the mode; it wrote nothing into the note.
  expect(await noteContent(app, 'dt')).toContain('Plain paragraph words')
  expect(app.errors).toEqual([])
})

test('note actions: find, bookmark, export PDF and delete — and restore from Trash', async () => {
  const { page } = app
  await seedNotes(app, [['pdf', 'Printable', '# Heading\n\nLine one\nLine two\n\n[site](https://example.com/page)']])
  await page.getByText('Printable', { exact: true }).click()
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'note actions' })
  // A disabled row explains itself rather than being silently greyed out.
  await expect(sheet.locator('.mobile-row')).toHaveText([
    'find in note', 'attach photo, video or fileswitch to editing first', 'bookmark',
    'make public', 'open in browsermake the note public first', 'export pdf', 'delete',
  ])
  await sheet.getByRole('button', { name: 'find in note' }).click()
  await expect(page.getByRole('textbox', { name: 'find in note' })).toBeVisible()
  await page.keyboard.press('Escape')

  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'bookmark', exact: true }).click()
  // (The bookmark flag is stored in the legacy is_pinned column — WAB-233.)
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_pinned: number }>("SELECT is_pinned FROM notes WHERE id = 'pdf'"))[0]?.is_pinned)).toBe(1)

  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'export pdf' }).click()
  await expect.poll(() => app.native.pdfs.length).toBe(1)
  expect(app.native.pdfs[0].fileName).toBe('Printable.pdf')
  expect(app.native.pdfs[0].html).toContain('Line one')
  await expect(page.getByRole('status').filter({ hasText: 'note exported as pdf' })).toBeVisible()

  // Web links leave the app (the note is already in reading view).
  await page.locator('.cm-content [data-href]').filter({ hasText: 'site' }).click()
  await expect.poll(() => app.native.opened).toEqual(['https://example.com/page'])

  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'delete' }).click()
  await page.getByRole('dialog', { name: 'delete this note?' }).getByRole('button', { name: 'delete' }).click()
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'pdf'"))[0]?.is_deleted)).toBe(1)
  // Trash is its own entry on the list, not hidden inside a *sort* menu.
  await page.getByRole('button', { name: 'trash (1)' }).click()
  await page.getByRole('button', { name: 'restore Printable' }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'pdf'"))[0]?.is_deleted)).toBe(0)
  await page.getByRole('button', { name: 'back to files' }).click()
  await expect(page.getByText('Printable', { exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('explorer: long-press row actions (bookmark), sort, and a flat list', async () => {
  const { page } = app
  await seedNotes(app, [['a', 'Projects/Alpha', 'A'], ['b', 'Beta', 'B']])
  // No folders: a title with a slash is one row showing the whole title.
  await expect(page.getByRole('button', { name: 'Projects/Alpha', exact: true })).toBeVisible()
  await expect(page.locator('.knowledge-folder')).toHaveCount(0)
  // The "…" is not shown on phone rows; a long-press opens the same actions.
  await expect(page.getByRole('button', { name: 'actions for Beta' })).toHaveCSS('opacity', '0')
  const { rest, held } = await longPress(page, '.knowledge-file-row:has-text("Beta")')
  // The hold draws nothing while it builds: no fill, no animation, no scale, no press class.
  expect(held).toEqual(rest)
  expect(held.animation).not.toMatch(/press/)
  expect(held.classes).not.toMatch(/pressing/)
  await page.getByRole('menuitem', { name: 'bookmark' }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_pinned: number }>("SELECT is_pinned FROM notes WHERE id = 'b'"))[0]?.is_pinned)).toBe(1)
  // The long-press did not also open the note.
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toBeVisible()
  await longPress(page, '.knowledge-file-row:has-text("Beta")')
  await expect(page.getByRole('menuitem')).toHaveText(['remove bookmark', 'move to trash'])
  await page.keyboard.press('Escape')
  // Modified (new to old) is the default; the menu holds only the sorts.
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe(null)
  await page.getByRole('button', { name: 'change sort order' }).click()
  await expect(page.getByRole('menuitem')).toHaveText(['file name (a to z)', '✓ modified time (new to old)', 'created time (new to old)'])
  await page.getByRole('menuitem', { name: 'created time (new to old)' }).click()
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe('created')
  expect(app.errors).toEqual([])
})

test('a note is private until published, and only then opens in the browser (WAB-45)', async () => {
  const { page } = app
  await seedNotes(app, [['shared', 'Shareable', 'body']])
  await page.getByText('Shareable', { exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'note actions' })
  const isPublic = () => page.evaluate(async () => (await window.sync.db.all<{ is_public: number }>("SELECT is_public FROM notes WHERE id = 'shared'"))[0]?.is_public)

  // A seeded note is private, so there is no web page to open.
  await expect.poll(isPublic).toBe(0)
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await expect(sheet.getByRole('button', { name: /open in browser/ })).toBeDisabled()

  await sheet.getByRole('button', { name: 'make public', exact: true }).click()
  await expect.poll(isPublic, { timeout: 5_000 }).toBe(1)

  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'open in browser', exact: true }).click()
  await expect.poll(() => app.native.opened).toEqual([`${app.api.url}/share/note/shared`])

  // Un-publishing takes the page away again.
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await sheet.getByRole('button', { name: 'make private', exact: true }).click()
  await expect.poll(isPublic, { timeout: 5_000 }).toBe(0)
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await expect(sheet.getByRole('button', { name: /open in browser/ })).toBeDisabled()

  expect(app.errors).toEqual([])
})
