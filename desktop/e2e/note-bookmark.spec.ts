// WAB-233 — the note action is BOOKMARK, not pin. The row menu offers
// "Bookmark"/"Remove bookmark", the word "Pin" is gone from the notes sidebar,
// and a bookmarked note shows up under the Bookmarks tab.
import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

test('a note is bookmarked from its row menu and listed under Bookmarks', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-bookmark-'))
  const server = await startStubApi()
  let app: ElectronApplication | undefined
  try {
    app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')],
      env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    page.on('console', message => {
      if (message.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(message.text())) errors.push(message.text())
    })

    // A real backend may be listening, so tag this note and look it up by tag.
    const name = `Bookmark subject ${Date.now()}`
    const title = page.getByRole('textbox', { name: 'Note title', exact: true })
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(name)
    await title.press('Enter')
    const stored = () => page.evaluate(async (noteTitle) => {
      const rows = await window.sync.db.all<{ is_pinned: number }>(
        'SELECT is_pinned FROM notes WHERE is_deleted = 0 AND title = ?', [noteTitle])
      return rows.map(row => row.is_pinned)
    }, name)
    await expect.poll(stored).toEqual([0])

    // The row menu says Bookmark — nothing in the sidebar says Pin.
    const sidebar = page.getByRole('complementary', { name: 'Note files' })
    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await expect(page.getByRole('menuitem', { name: 'Bookmark', exact: true })).toBeVisible()
    await expect(page.getByRole('menuitem', { name: /pin/i })).toHaveCount(0)
    await page.getByRole('menuitem', { name: 'Bookmark', exact: true }).click()

    // It persists (the column keeps its legacy name) …
    await expect.poll(stored, { timeout: 5_000 }).toEqual([1])
    // … and the menu now offers to take it off.
    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await expect(page.getByRole('menuitem', { name: 'Remove bookmark', exact: true })).toBeVisible()
    await page.keyboard.press('Escape')

    // The Bookmarks tab lists it; an unbookmarked sibling stays out.
    const other = `Plain subject ${Date.now()}`
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(other)
    await title.press('Enter')
    await sidebar.getByRole('button', { name: 'Bookmarks', exact: true }).click()
    await expect(sidebar.getByRole('button', { name: `Actions for ${name}` })).toBeVisible()
    await expect(sidebar.getByRole('button', { name: `Actions for ${other}` })).toHaveCount(0)
    await expect(sidebar.getByText(/pin/i)).toHaveCount(0)
    await page.screenshot({ path: join(tmpdir(), 'wab233-bookmarks.png') })

    // Removing the bookmark empties the tab and restores the empty-state copy.
    await sidebar.getByRole('button', { name: `Actions for ${name}` }).click()
    await page.getByRole('menuitem', { name: 'Remove bookmark', exact: true }).click()
    await expect.poll(stored, { timeout: 5_000 }).toEqual([0])
    await expect(sidebar.getByText('Bookmark a note to see it here.')).toBeVisible()

    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
