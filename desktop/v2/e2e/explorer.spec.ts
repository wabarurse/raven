// The note explorer and workspace keys: new note, a flat list (no folders),
// sort menu, the Notes / Bookmarks / Trash tabs, trash → restore / delete
// forever, quick switcher create + open, ⌘W / ⌘N, and the sidebar toggle
// pinned beside the traffic lights. (v1 behaviour from features/notes/NotesList.tsx +
// NoteScreen.tsx; v1 had no single spec for these.)
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const rows = (app: App) => app.page.evaluate(async () => window.sync.db.all<{ id: string; title: string; is_deleted: number }>('SELECT id, title, is_deleted FROM notes ORDER BY title'))

test('a flat list, sorting and the trash', async () => {
  await seedNotes(app, [['e1', 'Zeta', 'z'], ['e2', 'Alpha', 'a'], ['e3', 'Projects/Ideas', 'i']])
  const { page } = app
  const files = page.getByRole('complementary', { name: 'Note files' })
  const titles = () => files.locator('.knowledge-file-row .knowledge-file-name > span').allTextContents()
  // Modified time (new to old) is the default: editing a note moves it up,
  // rather than leaving the list in an order that looks arbitrary.
  await expect.poll(titles).toHaveLength(3)
  await page.evaluate(async () => window.sync.db.run("UPDATE notes SET updated_at = '2099-01-01T00:00:00.000Z' WHERE id = 'e1'"))
  // Don't reload on top of the launch sync: the in-flight request would be
  // torn down with the page and surface as an unhandled rejection.
  await expect(page.locator('.knowledge-vault [role=status]')).not.toHaveText(/^Syncing/)
  await app.reload()
  await expect.poll(async () => (await titles())[0]).toBe('Zeta')
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await expect(page.getByRole('menuitem', { name: '✓ Modified time (new to old)' })).toBeVisible()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  // There are no folders: a title with a slash is one row showing the whole title.
  await expect.poll(titles).toEqual(['Alpha', 'Projects/Ideas', 'Zeta'])
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe('title')

  await expect(files.locator('.knowledge-folder')).toHaveCount(0)
  await expect(files.getByRole('button', { name: 'New folder' })).toHaveCount(0)
  // No search tab either: the title strip holds only "new note", and the
  // places are words. (⌥Space / ⌘K spotlight is the search.)
  const strip = files.locator('.knowledge-file-strip')
  await expect(strip.getByRole('button')).toHaveCount(1)
  await expect(strip.getByRole('button', { name: '+ New' })).toBeVisible()
  await expect(files.getByRole('button', { name: 'Search notes', exact: true })).toHaveCount(0)
  await expect(files.getByRole('tablist', { name: 'Show' }).getByRole('tab')).toHaveText(['Notes', 'Bookmarks', 'Trash'])
  await expect(files.getByRole('button', { name: 'Collapse all folders' })).toHaveCount(0)
  await files.getByRole('button', { name: 'Actions for Alpha' }).click()
  await expect(page.getByRole('menuitem')).toHaveText(['Bookmark', 'Move to trash'])
  await page.keyboard.press('Escape')

  // The title is the whole title, and renaming sets exactly what was typed.
  await files.getByRole('button', { name: 'Projects/Ideas', exact: true }).click()
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  await expect(title).toHaveValue('Projects/Ideas')
  await expect(page.getByRole('tablist', { name: 'Open notes' }).getByRole('tab')).toHaveText(['Projects/Ideas'])
  await title.fill('Ideas')
  await title.press('Enter')
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e3')?.title).toBe('Ideas')
  // Dark is the only theme: the note menu has no theme switch.
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await expect(page.getByRole('menuitem', { name: 'Export PDF' })).toBeVisible()
  await expect(page.getByRole('menuitem', { name: /theme/i })).toHaveCount(0)
  await page.keyboard.press('Escape')

  // Trash → restore, then trash → delete forever.
  await files.getByRole('button', { name: 'Actions for Zeta' }).click()
  await page.getByRole('menuitem', { name: 'Move to trash' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')?.is_deleted).toBe(1)
  const trashTab = files.getByRole('tab', { name: 'Trash', exact: true })
  await trashTab.click()
  await expect(trashTab).toHaveAttribute('aria-selected', 'true')
  await expect(files.locator('.knowledge-section-label')).toHaveCount(0)
  await files.getByRole('button', { name: 'Restore Zeta' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')?.is_deleted).toBe(0)
  await expect(files.getByText('Nothing in Trash.')).toBeVisible()
  await files.getByRole('tab', { name: 'Notes', exact: true }).click()
  await files.getByRole('button', { name: 'Actions for Zeta' }).click()
  await page.getByRole('menuitem', { name: 'Move to trash' }).click()
  await trashTab.click()
  await files.getByRole('button', { name: 'Delete forever Zeta' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')).toBeUndefined()

  // The sidebar toggle lives beside the traffic lights and keeps its place
  // when the explorer is hidden, so it never jumps under the pointer.
  const toggle = page.getByRole('button', { name: 'Hide sidebar', exact: true })
  const before = await toggle.boundingBox()
  await toggle.click()
  await expect(files).toHaveCount(0)
  const shown = page.getByRole('button', { name: 'Show sidebar', exact: true })
  expect(await shown.boundingBox()).toEqual(before)
  await shown.click()
  await expect(files).toBeVisible()
  expect(app.errors).toEqual([])
})

test('quick switcher creates and opens notes; ⌘N and ⌘W', async () => {
  await seedNotes(app, [['q1', 'Existing quick', 'q']])
  const { page } = app
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  const tabs = page.getByRole('tablist', { name: 'Open notes' }).getByRole('tab')

  await page.keyboard.press('Meta+o')
  const input = page.getByRole('combobox', { name: 'Find or create a note' })
  await expect(input).toBeFocused()
  await input.fill('Brand new idea')
  await expect(page.getByRole('button', { name: 'Create “Brand new idea”' })).toBeVisible()
  await input.press('Enter')
  await expect(input).toHaveCount(0)
  await expect(title).toHaveValue('Brand new idea')
  await expect.poll(async () => (await rows(app)).map((r) => r.title)).toContain('Brand new idea')

  // The tab bar has no quick-switcher button; the note menu (and ⌘O) opens it.
  await expect(page.getByRole('button', { name: 'Quick switcher', exact: true })).toHaveCount(0)
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Quick switcher' }).click()
  await input.fill('existing')
  await expect(page.getByRole('option', { name: 'Existing quick' })).toHaveAttribute('aria-selected', 'true')
  await input.press('Enter')
  await expect(title).toHaveValue('Existing quick')
  await expect(tabs).toHaveCount(2)

  // Escape dismisses without opening anything.
  await page.keyboard.press('Meta+o')
  await page.keyboard.press('Escape')
  await expect(input).toHaveCount(0)

  // ⌘N creates and opens a note in a new tab; ⌘W closes the active tab.
  await page.locator('.knowledge-note-navigation').first().click()
  await page.keyboard.press('Meta+n')
  await expect(title).toHaveValue(/^new note \(\d+\)$/)
  await expect(tabs).toHaveCount(3)
  await page.keyboard.press('Meta+w')
  await expect(tabs).toHaveCount(2)
  expect(app.errors).toEqual([])
})
