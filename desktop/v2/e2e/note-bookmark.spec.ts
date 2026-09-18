// WAB-233 port: the note action is BOOKMARK, not pin. The row menu offers
// "bookmark"/"remove bookmark", no "pin" anywhere in the explorer, and a
// bookmarked note shows up under the Bookmarks tab.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch } from './harness'

test.afterAll(closeBrowser)

test('a note is bookmarked from its row menu and listed under Bookmarks', async () => {
  const app = await launch()
  try {
    const { page } = app
    const name = `Bookmark subject ${Date.now()}`
    const title = page.getByRole('textbox', { name: 'Note title', exact: true })
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(name)
    await title.press('Enter')
    const stored = () => page.evaluate(async (noteTitle) => {
      const rows = await window.sync.db.all<{ is_pinned: number }>('SELECT is_pinned FROM notes WHERE is_deleted = 0 AND title = ?', [noteTitle])
      return rows.map(row => row.is_pinned)
    }, name)
    await expect.poll(stored).toEqual([0])

    const sidebar = page.getByRole('complementary', { name: 'Note files' })
    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await expect(page.getByRole('menuitem', { name: 'Bookmark', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: /pin/i })).toHaveCount(0)
    await page.getByRole('menuitem', { name: 'Bookmark', exact: true }).click()

    await expect.poll(stored, { timeout: 5_000 }).toEqual([1])
    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await expect(page.getByRole('menuitem', { name: 'Remove bookmark', exact: true })).toBeVisible()
    await page.keyboard.press('Escape')

    const other = `Plain subject ${Date.now()}`
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(other)
    await title.press('Enter')
    await sidebar.getByRole('button', { name: 'Bookmarks', exact: true }).click()
    await expect(sidebar.getByRole('button', { name: `Actions for ${name}` })).toBeVisible()
    await expect(sidebar.getByRole('button', { name: `Actions for ${other}` })).toHaveCount(0)
    await expect(sidebar.getByText(/pin/i)).toHaveCount(0)

    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await page.getByRole('menuitem', { name: 'Remove bookmark', exact: true }).click()
    await expect.poll(stored, { timeout: 5_000 }).toEqual([0])
    await expect(sidebar.getByText('Bookmark a note to see it here.')).toBeVisible()
    expect(app.errors).toEqual([])
  } finally {
    await app.close()
  }
})
