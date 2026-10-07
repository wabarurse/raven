// WAB-45 port: a note is PRIVATE until published. "Make public" flips the flag,
// "Open in browser" hands /share/note/{uuid} to the system browser (recorded by
// the harness as `window.__native.opened`), and it is disabled while the note
// is private. The graph has its own link, to a page that hides every name.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes } from './harness'

test.afterAll(closeBrowser)

const opened = (app: Awaited<ReturnType<typeof launch>>) =>
  app.page.evaluate(() => (window as unknown as { __native: { opened: string[] } }).__native.opened)

test('a note is private until published, and only then opens in the browser', async () => {
  const app = await launch()
  try {
    const { page } = app
    const id = '11111111-1111-1111-1111-111111111111'
    await seedNotes(app, [[id, 'Shared subject', 'body']])
    await app.reload()

    const isPublic = () =>
      page.evaluate(async (noteId) => {
        const rows = await window.sync.db.all<{ is_public: number }>('SELECT is_public FROM notes WHERE id = ?', [noteId])
        return rows[0]?.is_public
      }, id)

    await page.getByRole('button', { name: 'Shared subject', exact: true }).first().click()

    // A seeded note is private, so there is no page to open — and no globe on its row.
    await expect.poll(isPublic).toBe(0)
    const row = page.locator('.knowledge-file-row', { has: page.getByRole('button', { name: 'Shared subject', exact: true }) }).first()
    await expect(row.getByRole('img', { name: 'Public', exact: true })).toHaveCount(0)
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    await expect(page.getByRole('menuitem', { name: 'Open in browser', exact: true })).toBeDisabled()

    // The switch flips the flag and keeps the menu open, so the row right under it is now live.
    await page.getByRole('switch', { name: 'Public link', exact: true }).click()
    await expect.poll(isPublic, { timeout: 5_000 }).toBe(1)
    await expect(page.getByRole('switch', { name: 'Public link', exact: true })).toHaveAttribute('aria-checked', 'true')
    // The list row now wears the faint globe.
    await expect(row.getByRole('img', { name: 'Public', exact: true })).toBeVisible()
    await page.getByRole('menuitem', { name: 'Open in browser', exact: true }).click()
    await expect.poll(() => opened(app)).toEqual([`${app.api.url}/share/note/${id}`])

    expect(app.errors, app.errors.join('\n')).toEqual([])
  } finally {
    await app.close()
  }
})

test('the graph header opens the anonymous graph', async () => {
  const app = await launch()
  try {
    const { page } = app
    await page.getByRole('button', { name: 'Graph', exact: true }).click()
    await page.getByRole('button', { name: 'Open in browser', exact: true }).click()

    // One link for the whole graph — no note id, because the page it opens
    // carries no note names or ids either, published or not.
    await expect.poll(() => opened(app)).toEqual([`${app.api.url}/share/graph`])

    expect(app.errors, app.errors.join('\n')).toEqual([])
  } finally {
    await app.close()
  }
})
