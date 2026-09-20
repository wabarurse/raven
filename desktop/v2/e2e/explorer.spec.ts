// The note explorer and workspace keys: new note, new-folder dialog, move to
// folder, sort menu, trash → restore / delete forever, quick switcher
// create + open, ⌘W / ⌘N. (v1 behaviour from features/notes/NotesList.tsx +
// NoteScreen.tsx; v1 had no single spec for these.)
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const rows = (app: App) => app.page.evaluate(async () => window.sync.db.all<{ id: string; title: string; is_deleted: number }>('SELECT id, title, is_deleted FROM notes ORDER BY title'))

test('folders, moving, sorting and the trash', async () => {
  await seedNotes(app, [['e1', 'Zeta', 'z'], ['e2', 'Alpha', 'a']])
  const { page } = app
  const files = page.getByRole('complementary', { name: 'Note files' })
  const titles = () => files.locator('.knowledge-file-row .knowledge-file-name > span').allTextContents()
  // Modified time (new to old) is the default: editing a note moves it up,
  // rather than leaving the list in an order that looks arbitrary.
  await expect.poll(titles).toHaveLength(2)
  await page.evaluate(async () => window.sync.db.run("UPDATE notes SET updated_at = '2099-01-01T00:00:00.000Z' WHERE id = 'e1'"))
  // Don't reload on top of the launch sync: the in-flight request would be
  // torn down with the page and surface as an unhandled rejection.
  await expect(page.locator('.knowledge-vault [role=status]')).not.toHaveText(/^Syncing/)
  await app.reload()
  await expect.poll(titles).toEqual(['Zeta', 'Alpha'])
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await expect(page.getByRole('menuitem', { name: '✓ Modified time (new to old)' })).toBeVisible()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  await expect.poll(titles).toEqual(['Alpha', 'Zeta'])
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.notes.sort'))).toBe('title')

  // New folder → a note inside it, shown under a collapsible folder row.
  await files.getByRole('button', { name: 'New folder' }).click()
  const dialog = page.getByRole('dialog', { name: 'New folder' })
  await dialog.getByRole('textbox', { name: 'Destination folder' }).fill('Projects/Ideas')
  await dialog.getByRole('button', { name: 'Create' }).click()
  await expect(dialog).toHaveCount(0)
  await expect.poll(async () => (await rows(app)).map((r) => r.title)).toContain('Projects/Ideas/Untitled')
  const folder = files.getByRole('button', { name: 'Projects', exact: true })
  await expect(folder).toHaveAttribute('aria-expanded', 'true')
  await folder.click()
  await expect(folder).toHaveAttribute('aria-expanded', 'false')
  await expect(files.getByRole('button', { name: 'Ideas', exact: true })).toHaveCount(0)
  await folder.click()

  // Move Alpha into Projects.
  await files.getByRole('button', { name: 'Actions for Alpha' }).click()
  await page.getByRole('menuitem', { name: 'Move to folder…' }).click()
  const move = page.getByRole('dialog', { name: 'Move note' })
  await move.getByRole('textbox', { name: 'Destination folder' }).fill('/Projects/')
  await move.getByRole('button', { name: 'Move' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e2')?.title).toBe('Projects/Alpha')

  // Trash → restore, then trash → delete forever.
  await files.getByRole('button', { name: 'Actions for Zeta' }).click()
  await page.getByRole('menuitem', { name: 'Move to trash' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')?.is_deleted).toBe(1)
  await files.getByRole('button', { name: 'Trash', exact: true }).click()
  await expect(files.locator('.knowledge-section-label')).toHaveText('Trash')
  await files.getByRole('button', { name: 'Restore Zeta' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')?.is_deleted).toBe(0)
  await expect(files.getByText('Nothing in Trash.')).toBeVisible()
  await files.getByRole('button', { name: 'Back to files' }).click()
  await files.getByRole('button', { name: 'Actions for Zeta' }).click()
  await page.getByRole('menuitem', { name: 'Move to trash' }).click()
  await files.getByRole('button', { name: 'Trash', exact: true }).click()
  await files.getByRole('button', { name: 'Delete forever Zeta' }).click()
  await expect.poll(async () => (await rows(app)).find((r) => r.id === 'e1')).toBeUndefined()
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

  await page.getByRole('button', { name: 'Quick switcher', exact: true }).click()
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
