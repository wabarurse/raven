// WAB-252 — the explorer and the note each scroll on their own; the page never
// does. Sorted by a time (the default: modified, new to old), the explorer
// folds its rows under collapsible date groups.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december']
const noon = (daysAgo: number) => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), d.getDate() - daysAgo, 12).toISOString() }

test('the explorer and the note scroll on their own; the page never does', async () => {
  const long = Array.from({ length: 150 }, (_, i) => `line ${i} of a long note, long enough to need its own scroll bar`).join('\n\n')
  await seedNotes(app, Array.from({ length: 60 }, (_, i): [string, string, string] => [`s${i}`, `Scroll ${i}`, i === 0 ? long : 'short']))
  const { page } = app
  await page.getByRole('button', { name: 'Scroll 0', exact: true }).click()
  await page.locator('.cm-content').waitFor()

  const measure = () => page.evaluate(() => {
    const box = (el: Element | null) => (el ? { overflows: el.scrollHeight > el.clientHeight + 1, top: el.scrollTop, overflowY: getComputedStyle(el).overflowY } : null)
    return {
      page: { ...box(document.documentElement), scrollY: window.scrollY, bodyOverflow: getComputedStyle(document.body).overflowY },
      app: box(document.querySelector('.knowledge-app')),
      files: box(document.querySelector('.knowledge-file-scroll')),
      note: box(document.querySelector('.knowledge-note-pane .cm-scroller')),
    }
  })
  const before = await measure()
  // The page and the app shell are sealed; the two panes are the only scroll areas.
  expect(before.page).toMatchObject({ overflows: false, scrollY: 0, bodyOverflow: 'hidden' })
  expect(before.app).toMatchObject({ overflows: false, overflowY: 'hidden' })
  expect(before.files).toMatchObject({ overflows: true, overflowY: 'auto', top: 0 })
  expect(before.note).toMatchObject({ overflows: true, overflowY: 'auto', top: 0 })

  // Wheel over the note: only the note moves.
  await page.locator('.knowledge-note-pane .cm-scroller').hover()
  await page.mouse.wheel(0, 600)
  await expect.poll(async () => (await measure()).note!.top).toBeGreaterThan(300)
  let now = await measure()
  expect(now.files!.top).toBe(0)
  expect(now.page.scrollY).toBe(0)

  // Wheel over the explorer: only the explorer moves.
  await page.locator('.knowledge-file-scroll').hover()
  await page.mouse.wheel(0, 400)
  await expect.poll(async () => (await measure()).files!.top).toBeGreaterThan(200)
  now = await measure()
  expect(now.note!.top).toBeGreaterThan(300)
  expect(now.page.scrollY).toBe(0)
  expect(app.errors).toEqual([])
})

test('sorted by time, the explorer folds notes under collapsible date groups', async () => {
  await seedNotes(app, [['d1', 'Fresh', 'a'], ['d2', 'Also fresh', 'b'], ['d3', 'From yesterday', 'c'], ['d4', 'Older', 'd'], ['d5', 'Projects/Nested old', 'e']])
  const { page } = app
  const older = noon(45)
  await page.evaluate(async ({ yesterday, older }) => {
    // The seed stamps every note alike; Fresh is the latest edit.
    await window.sync.db.run("UPDATE notes SET updated_at = ? WHERE id = 'd1'", [new Date().toISOString()])
    await window.sync.db.run("UPDATE notes SET updated_at = ?, created_at = ? WHERE id = 'd3'", [yesterday, yesterday])
    await window.sync.db.run("UPDATE notes SET updated_at = ?, created_at = ? WHERE id IN ('d4', 'd5')", [older, older])
    // Created long ago, edited today: the modified sort files it under today, the created sort under its month.
    await window.sync.db.run("UPDATE notes SET created_at = ? WHERE id = 'd2'", [older])
  }, { yesterday: noon(1), older })
  await expect(page.locator('.knowledge-vault [role=status]')).not.toHaveText(/^Syncing/)
  await app.reload()

  const files = page.getByRole('complementary', { name: 'Note files' })
  const folds = files.locator('.knowledge-date-fold')
  const olderDate = new Date(older)
  const olderLabel = MONTHS[olderDate.getMonth()] + (olderDate.getFullYear() === new Date().getFullYear() ? '' : ' ' + olderDate.getFullYear())
  // Modified (new to old) is the default, so the groups are already there, newest first, lowercase, each with its count.
  await expect(folds).toHaveText([`today2 notes`, `yesterday1 note`, `${olderLabel}2 notes`])
  await expect(folds.nth(0)).toHaveAttribute('aria-expanded', 'true')
  const rowsUnder = (label: string) => files.locator(`.knowledge-date-group[aria-label="${label}"] .knowledge-file-row .knowledge-file-name > span`)
  await expect(rowsUnder('today')).toHaveText(['Fresh', 'Also fresh'])
  await expect(rowsUnder('yesterday')).toHaveText(['From yesterday'])
  // The folder tree still works inside a group.
  await expect(files.locator(`.knowledge-date-group[aria-label="${olderLabel}"] .knowledge-folder`)).toHaveText('Projects')
  await expect(rowsUnder(olderLabel)).toHaveText(['Nested old', 'Older'])

  // Fold today away: its rows go, the others stay.
  await folds.nth(0).click()
  await expect(folds.nth(0)).toHaveAttribute('aria-expanded', 'false')
  await expect(rowsUnder('today')).toHaveCount(0)
  await expect(rowsUnder('yesterday')).toHaveCount(1)
  await folds.nth(0).click()
  await expect(rowsUnder('today')).toHaveCount(2)

  // Created time groups by the creation date instead.
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'Created time (new to old)', exact: true }).click()
  await expect(folds).toHaveText([`today1 note`, `yesterday1 note`, `${olderLabel}3 notes`])
  await expect(rowsUnder(olderLabel)).toHaveText(['Nested old', 'Also fresh', 'Older'])

  // File name (A to Z) is a flat list: no groups at all.
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  await expect(folds).toHaveCount(0)
  await expect(files.locator('.knowledge-file-row .knowledge-file-name > span')).toHaveText(['Nested old', 'Also fresh', 'Fresh', 'From yesterday', 'Older']) // folders lead the flat tree
  expect(app.errors).toEqual([])
})
