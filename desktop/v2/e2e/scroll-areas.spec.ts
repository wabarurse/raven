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
  // No folders: a title with a slash is a plain row inside its group.
  await expect(files.locator('.knowledge-folder')).toHaveCount(0)
  await expect(rowsUnder(olderLabel)).toHaveText(['Older', 'Projects/Nested old'])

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
  await expect(rowsUnder(olderLabel)).toHaveText(['Also fresh', 'Older', 'Projects/Nested old'])

  // File name (A to Z) is a flat list: no groups at all.
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  await expect(folds).toHaveCount(0)
  await expect(files.locator('.knowledge-file-row .knowledge-file-name > span')).toHaveText(['Also fresh', 'Fresh', 'From yesterday', 'Older', 'Projects/Nested old'])
  expect(app.errors).toEqual([])
})

test('the tab strip scrolls sideways with its own bar and keeps the active tab in view', async () => {
  await seedNotes(app, Array.from({ length: 14 }, (_, i): [string, string, string] => [`t${i}`, `Tab ${String(i).padStart(2, '0')}`, 'x']))
  const { page } = app
  const files = page.getByRole('complementary', { name: 'Note files' })
  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  const strip = page.getByRole('tablist', { name: 'Open notes' })
  const measure = () => strip.evaluate((el: HTMLElement) => {
    const active = el.querySelector('.knowledge-tab.is-active')?.getBoundingClientRect(), box = el.getBoundingClientRect()
    return { overflows: el.scrollWidth > el.clientWidth + 1, overflowX: getComputedStyle(el).overflowX, left: el.scrollLeft, activeInView: !!active && active.left >= box.left - 1 && active.right <= box.right + 1 }
  })
  // A couple of tabs fit: nothing to scroll.
  await files.getByRole('button', { name: 'Tab 00', exact: true }).click()
  await files.getByRole('button', { name: 'Tab 01', exact: true }).click()
  expect(await measure()).toMatchObject({ overflows: false, overflowX: 'auto' })
  for (let i = 2; i < 14; i++) await files.getByRole('button', { name: `Tab ${String(i).padStart(2, '0')}`, exact: true }).click()
  await expect(strip.getByRole('tab')).toHaveCount(14)
  // Too many to fit: the strip scrolls sideways (this harness draws no bars; the binary's self-test
  // checks the bar itself), and the newest (active) tab is scrolled into view.
  await expect.poll(measure).toMatchObject({ overflows: true, activeInView: true })
  expect((await measure()).left).toBeGreaterThan(0)
  // Going back to the first tab scrolls it into view again.
  await page.keyboard.press('Control+Tab')
  await expect(strip.getByRole('tab', { selected: true })).toHaveText('Tab 00')
  await expect.poll(measure).toMatchObject({ left: 0, activeInView: true })
  // The page itself still never scrolls.
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth)).toBe(true)
  expect(app.errors).toEqual([])
})
