// WAB-252 — the explorer and the note each scroll on their own; the page never
// does. Sorted by a time (now the default: modified, new to old), the explorer
// folds its rows under collapsible date groups. v2's scroll-areas.spec.ts is
// the same scenario over the Tauri harness.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december']
const noon = (daysAgo: number) => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), d.getDate() - daysAgo, 12).toISOString() }

let app: ElectronApplication | undefined, page: Page, userData: string, server: Awaited<ReturnType<typeof startStubApi>>, errors: string[]
test.beforeEach(async () => {
  userData = mkdtempSync(join(tmpdir(), 'twozero-scroll-'))
  server = await startStubApi()
  app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  page = await app.firstWindow()
  errors = []
  page.on('pageerror', error => errors.push(String(error)))
  await page.getByRole('button', { name: '+ New' }).waitFor()
})
test.afterEach(async () => { await app?.close(); await stopStubApi(server); rmSync(userData, { recursive: true, force: true }) })

// A real backend may be listening, so every seeded title carries a unique tag.
const tag = () => `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`
async function seed(rows: [id: string, title: string, content: string][]) {
  await page.evaluate(async rows => {
    const now = new Date().toISOString()
    for (const [id, title, body] of rows) await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 0)', [id, title, body, now, now])
  }, rows)
  await page.reload()
  await page.getByRole('button', { name: '+ New' }).waitFor()
}

test('the explorer and the note scroll on their own; the page never does', async () => {
  const t = tag()
  const long = Array.from({ length: 150 }, (_, i) => `line ${i} of a long note, long enough to need its own scroll bar`).join('\n\n')
  await seed(Array.from({ length: 60 }, (_, i): [string, string, string] => [`${t}-s${i}`, `Scroll ${t} ${i}`, i === 0 ? long : 'short']))
  await page.getByRole('button', { name: `Scroll ${t} 0`, exact: true }).click()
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
  expect(before.page).toMatchObject({ overflows: false, scrollY: 0, bodyOverflow: 'hidden' })
  expect(before.app).toMatchObject({ overflows: false, overflowY: 'hidden' })
  expect(before.files).toMatchObject({ overflows: true, overflowY: 'auto', top: 0 })
  expect(before.note).toMatchObject({ overflows: true, overflowY: 'auto', top: 0 })

  await page.locator('.knowledge-note-pane .cm-scroller').hover()
  await page.mouse.wheel(0, 600)
  await expect.poll(async () => (await measure()).note!.top).toBeGreaterThan(300)
  let now = await measure()
  expect(now.files!.top).toBe(0)
  expect(now.page.scrollY).toBe(0)

  await page.locator('.knowledge-file-scroll').hover()
  await page.mouse.wheel(0, 400)
  await expect.poll(async () => (await measure()).files!.top).toBeGreaterThan(200)
  now = await measure()
  expect(now.note!.top).toBeGreaterThan(300)
  expect(now.page.scrollY).toBe(0)
  expect(errors).toEqual([])
})

test('sorted by time, the explorer folds notes under collapsible date groups', async () => {
  const t = tag()
  await seed([[`${t}-d1`, `Fresh ${t}`, 'a'], [`${t}-d2`, `Also fresh ${t}`, 'b'], [`${t}-d3`, `From yesterday ${t}`, 'c'], [`${t}-d4`, `Older ${t}`, 'd'], [`${t}-d5`, `Projects ${t}/Nested old ${t}`, 'e']])
  const older = noon(45)
  await page.evaluate(async ({ t, yesterday, older }) => {
    await window.sync.db.run('UPDATE notes SET updated_at = ? WHERE id = ?', [new Date().toISOString(), `${t}-d1`])
    await window.sync.db.run('UPDATE notes SET updated_at = ?, created_at = ? WHERE id = ?', [yesterday, yesterday, `${t}-d3`])
    await window.sync.db.run('UPDATE notes SET updated_at = ?, created_at = ? WHERE id IN (?, ?)', [older, older, `${t}-d4`, `${t}-d5`])
    await window.sync.db.run('UPDATE notes SET created_at = ? WHERE id = ?', [older, `${t}-d2`])
  }, { t, yesterday: noon(1), older })
  await page.reload()
  await page.getByRole('button', { name: '+ New' }).waitFor()

  const files = page.getByRole('complementary', { name: 'Note files' })
  const folds = files.locator('.knowledge-date-fold')
  const olderDate = new Date(older)
  const olderLabel = MONTHS[olderDate.getMonth()] + (olderDate.getFullYear() === new Date().getFullYear() ? '' : ' ' + olderDate.getFullYear())
  const label = (i: number) => folds.nth(i).locator('span').first()
  // Modified (new to old) is the default: groups newest first, lowercase, and only our rows inside them.
  await expect(label(0)).toHaveText('today')
  await expect(label(1)).toHaveText('yesterday')
  await expect(folds.filter({ hasText: olderLabel })).toHaveCount(1)
  const rowsUnder = (name: string) => files.locator(`.knowledge-date-group[aria-label="${name}"] .knowledge-file-row .knowledge-file-name > span`).filter({ hasText: t })
  await expect(rowsUnder('today')).toHaveText([`Fresh ${t}`, `Also fresh ${t}`])
  await expect(rowsUnder('yesterday')).toHaveText([`From yesterday ${t}`])
  // No folders: a title with a slash is a plain row inside its group.
  await expect(files.locator('.knowledge-folder')).toHaveCount(0)
  await expect(rowsUnder(olderLabel)).toHaveText([`Older ${t}`, `Projects ${t}/Nested old ${t}`])

  await folds.nth(0).click()
  await expect(folds.nth(0)).toHaveAttribute('aria-expanded', 'false')
  await expect(rowsUnder('today')).toHaveCount(0)
  await expect(rowsUnder('yesterday')).toHaveCount(1)
  await folds.nth(0).click()
  await expect(rowsUnder('today')).toHaveCount(2)

  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'Created time (new to old)', exact: true }).click()
  await expect(rowsUnder('today')).toHaveText([`Fresh ${t}`])
  await expect(rowsUnder(olderLabel)).toHaveText([`Also fresh ${t}`, `Older ${t}`, `Projects ${t}/Nested old ${t}`])

  await files.getByRole('button', { name: 'Change sort order' }).click()
  await page.getByRole('menuitem', { name: 'File name (A to Z)', exact: true }).click()
  await expect(folds).toHaveCount(0)
  await expect(files.locator('.knowledge-file-row .knowledge-file-name > span').filter({ hasText: t })).toHaveText([`Also fresh ${t}`, `Fresh ${t}`, `From yesterday ${t}`, `Older ${t}`, `Projects ${t}/Nested old ${t}`])
  expect(errors).toEqual([])
})

test('the tab strip scrolls sideways with its own bar and keeps the active tab in view', async () => {
  const t = tag()
  const name = (i: number) => `Tab ${t} ${String(i).padStart(2, '0')}`
  await seed(Array.from({ length: 14 }, (_, i): [string, string, string] => [`${t}-t${i}`, name(i), 'x']))
  const files = page.getByRole('complementary', { name: 'Note files' })
  const strip = page.getByRole('tablist', { name: 'Open notes' })
  const measure = () => strip.evaluate((el: HTMLElement) => {
    const active = el.querySelector('.knowledge-tab.is-active')?.getBoundingClientRect(), box = el.getBoundingClientRect()
    return { overflows: el.scrollWidth > el.clientWidth + 1, bar: el.offsetHeight - el.clientHeight, left: el.scrollLeft, activeInView: !!active && active.left >= box.left - 1 && active.right <= box.right + 1 }
  })
  await files.getByRole('button', { name: name(0), exact: true }).click()
  await files.getByRole('button', { name: name(1), exact: true }).click()
  expect(await measure()).toMatchObject({ overflows: false, bar: 0 })
  for (let i = 2; i < 14; i++) await files.getByRole('button', { name: name(i), exact: true }).click()
  await expect(strip.getByRole('tab')).toHaveCount(14)
  // Too many to fit: a horizontal bar appears under the tabs, and the newest (active) tab is scrolled into view.
  await expect.poll(measure).toMatchObject({ overflows: true, activeInView: true })
  const end = await measure()
  expect(end.bar).toBeGreaterThan(0)
  expect(end.left).toBeGreaterThan(0)
  await page.keyboard.press('Control+Tab')
  await expect(strip.getByRole('tab', { selected: true })).toHaveText(name(0))
  await expect.poll(measure).toMatchObject({ left: 0, activeInView: true })
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth)).toBe(true)
  expect(errors).toEqual([])
})
