// The Notes tab and a note on the phone (the Expo app's app/(tabs)/notes and
// app/notes/[id]): the shared explorer at phone width, the shared editor with
// the formatting bar, the bottom navigation, and the note's sheets.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('create a note from the list, type into it, and find it again', async () => {
  const { page } = app
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  await expect(title).toHaveValue('new note (1)')
  await title.fill('Groceries')
  await title.press('Enter')
  const editor = page.locator('.notes-editor .cm-content').first()
  await editor.click()
  await page.keyboard.type('Buy oat milk')
  await expect.poll(async () => (await page.evaluate(() => window.sync.db.all<{ title: string; content: string }>('SELECT title, content FROM notes')))).toEqual([{ title: 'Groceries', content: 'Buy oat milk' }])
  // "All features" returns to the list; the note is there and opens again.
  // Done (the header's "Dismiss keyboard") ends editing; the bottom navigation returns.
  await page.locator('.mobile-note-header').getByRole('button', { name: 'Dismiss keyboard', exact: true }).click()
  await expect(page.getByRole('navigation', { name: 'Note navigation' })).toBeVisible()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'All features', exact: true }).click()
  await page.getByRole('button', { name: 'Search notes', exact: true }).click()
  await page.getByRole('textbox', { name: 'Search notes', exact: true }).fill('oat milk')
  await page.locator('.knowledge-file-scroll').getByText('Groceries', { exact: true }).click()
  await expect(title).toHaveValue('Groceries')
  expect(app.errors).toEqual([])
})

test('the formatting bar shows while editing and applies commands without moving focus', async () => {
  const { page } = app
  await seedNotes(app, [['fmt', 'Toolbar audit', 'Select these words']])
  await page.getByText('Toolbar audit', { exact: true }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  const bar = page.getByRole('toolbar', { name: 'Formatting' })
  await expect(bar).toHaveCount(0)
  await expect(page.getByRole('navigation', { name: 'Note navigation' })).toBeVisible()
  await editor.click()
  await expect(bar).toBeVisible()
  await expect(page.getByRole('navigation', { name: 'Note navigation' })).toHaveCount(0)
  await page.keyboard.press('ControlOrMeta+Home')
  await page.keyboard.press('ControlOrMeta+Shift+End')
  await bar.getByRole('button', { name: 'Bold', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('**Select these words**')
  await expect(editor).toBeFocused()
  await bar.getByRole('button', { name: 'Undo', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('Select these words')
  await bar.getByRole('button', { name: 'Redo', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('**Select these words**')
  await bar.getByRole('button', { name: 'Checklist', exact: true }).click()
  await expect.poll(() => noteContent(app, 'fmt')).toBe('- [ ] **Select these words**')
  // Editing the inline title counts as editing too; Enter ends it.
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  await title.focus()
  await expect(bar).toBeVisible()
  await title.press('Enter')
  await expect(bar).toHaveCount(0)
  // The bar's own dismiss button ends an editing session too.
  await editor.click()
  await expect(bar).toBeVisible()
  await bar.getByRole('button', { name: 'Dismiss keyboard', exact: true }).click()
  await expect(bar).toHaveCount(0)
  await expect(editor).not.toBeFocused()
  // Reading view is not editable, and the header toggle switches back.
  await page.getByRole('button', { name: 'Reading view', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  await editor.click()
  await expect(bar).toHaveCount(0)
  await page.getByRole('button', { name: 'Edit note', exact: true }).click()
  await expect(editor).toHaveAttribute('contenteditable', 'true')
  expect(app.errors).toEqual([])
})

test('bottom navigation: new note, back/forward, tabs and the quick switcher', async () => {
  const { page } = app
  await seedNotes(app, [['one', 'First note', 'One'], ['two', 'Second note', 'Two']])
  await page.getByText('First note', { exact: true }).click()
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  await expect(title).toHaveValue('First note')
  await page.getByRole('button', { name: 'Quick switcher', exact: true }).click()
  await page.getByRole('combobox', { name: 'Find or create a note' }).fill('Second')
  await page.getByRole('option', { name: 'Second note' }).click()
  await expect(title).toHaveValue('Second note')
  await expect(page.getByRole('button', { name: 'Open tabs, 2' })).toBeVisible()
  await page.getByRole('button', { name: 'Back', exact: true }).click()
  await expect(title).toHaveValue('First note')
  await page.getByRole('button', { name: 'Forward', exact: true }).click()
  await expect(title).toHaveValue('Second note')
  await page.getByRole('button', { name: 'New note', exact: true }).click()
  await expect(title).toHaveValue('new note (1)')
  await page.getByRole('button', { name: 'Open tabs, 3' }).click()
  const tabs = page.getByRole('dialog', { name: 'Open tabs' })
  await expect(tabs.getByRole('button', { name: /^Open / })).toHaveCount(3)
  await tabs.getByRole('button', { name: 'Close First note' }).click()
  await expect(tabs.getByRole('button', { name: /^Open / })).toHaveCount(2)
  await tabs.getByRole('button', { name: 'Open Second note' }).click()
  await expect(title).toHaveValue('Second note')
  // The header title opens the switcher too; creating from it opens the new note.
  await page.getByRole('button', { name: 'Find or switch notes' }).click()
  await page.getByRole('combobox', { name: 'Find or create a note' }).fill('Brand new idea')
  await page.getByRole('button', { name: 'Create “Brand new idea”' }).click()
  await expect(title).toHaveValue('Brand new idea')
  expect(app.errors).toEqual([])
})

test('outline & links, bookmark, theme, related items, local graph and trash', async () => {
  const { page } = app
  const target = '# Destination\n\nIntro\n\n## Second heading\n\nMore text #topic'
  await seedNotes(app, [['target', 'Target', target], ['source', 'Source', 'See [[Target]] here'], ['mention', 'Mention', 'Talks about Target plainly']])
  await page.getByText('Target', { exact: true }).click()
  await page.getByRole('button', { name: 'Outline and links', exact: true }).click()
  const outline = page.getByRole('dialog', { name: 'Outline & links' })
  await expect(outline.getByRole('button', { name: 'Destination', exact: true })).toBeVisible()
  await expect(outline.getByText('#topic')).toBeVisible()
  await expect(outline.getByRole('button', { name: /^Source/ })).toBeVisible() // backlink
  await expect(outline.getByRole('button', { name: 'Mention', exact: true })).toBeVisible() // unlinked mention
  await outline.getByRole('button', { name: /^Source/ }).click()
  await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('Source')

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Bookmark note', exact: true }).click()
  // (The bookmark flag is stored in the legacy is_pinned column — WAB-233.)
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_pinned: number }>("SELECT is_pinned FROM notes WHERE id = 'source'"))[0]?.is_pinned)).toBe(1)
  await page.getByRole('button', { name: 'Light theme', exact: true }).click()
  await expect(page.locator('.mobile-note')).toHaveClass(/is-light/)
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Related items', exact: true }).click()
  await expect(page.getByRole('dialog', { name: 'Link picker' })).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(page.getByRole('dialog', { name: 'Link picker' })).toHaveCount(0)

  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Local graph', exact: true }).click()
  await expect(page.getByRole('button', { name: 'Graph', exact: true })).toHaveAttribute('aria-current', 'page')
  await expect(page.locator('.knowledge-graph-header')).toContainText('Local graph')
  await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
  await page.getByRole('button', { name: 'Back to note', exact: true }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')

  await page.getByText('Source', { exact: true }).click()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Move to Trash', exact: true }).click()
  await page.getByRole('dialog', { name: 'Move note to Trash?' }).getByRole('button', { name: 'Move to Trash' }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'source'"))[0]?.is_deleted)).toBe(1)
  // Restore from Trash in the explorer.
  await page.getByRole('button', { name: 'Trash', exact: true }).click()
  await page.getByRole('button', { name: 'Restore Source' }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ is_deleted: number }>("SELECT is_deleted FROM notes WHERE id = 'source'"))[0]?.is_deleted)).toBe(0)
  expect(app.errors).toEqual([])
})

test('export PDF hands print-ready HTML to the share sheet; web links leave the app', async () => {
  const { page } = app
  await seedNotes(app, [['pdf', 'Printable', '# Heading\n\nLine one\nLine two\n\n[site](https://example.com/page)']])
  await page.getByText('Printable', { exact: true }).click()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Export PDF', exact: true }).click()
  await expect.poll(() => app.native.pdfs.length).toBe(1)
  expect(app.native.pdfs[0].fileName).toBe('Printable.pdf')
  expect(app.native.pdfs[0].html).toContain('Line one')
  await expect(page.getByRole('status').filter({ hasText: 'Note exported as PDF' })).toBeVisible()
  await page.getByRole('button', { name: 'Reading view', exact: true }).click()
  await page.locator('.cm-content [data-href]').filter({ hasText: 'site' }).click()
  await expect.poll(() => app.native.opened).toEqual(['https://example.com/page'])
  expect(app.errors).toEqual([])
})

test('explorer: folders, move, bookmarks and the folder filter', async () => {
  const { page } = app
  await seedNotes(app, [['a', 'Projects/Alpha', 'A'], ['b', 'Beta', 'B']])
  await expect(page.getByRole('button', { name: 'Projects', exact: false }).first()).toBeVisible()
  await page.getByRole('button', { name: 'Actions for Beta' }).click()
  await page.getByRole('menuitem', { name: 'Move to folder…' }).click()
  await page.getByRole('textbox', { name: 'Destination folder' }).fill('Projects')
  await page.getByRole('button', { name: 'Move', exact: true }).click()
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ title: string }>("SELECT title FROM notes WHERE id = 'b'"))[0]?.title)).toBe('Projects/Beta')
  await page.getByRole('button', { name: 'Folders', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Projects' }).click()
  await expect(page.locator('.knowledge-section-label')).toHaveText('Projects')
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('Untitled')
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ title: string }>("SELECT title FROM notes WHERE title LIKE 'Projects/Untitled%'")).length)).toBe(1)
  expect(app.errors).toEqual([])
})
