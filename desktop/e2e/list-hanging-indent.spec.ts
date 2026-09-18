import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'

// WAB-229: bullet points' new lines start where the line above started.
//   1. Enter on a nested bullet opens the next bullet at the same indentation.
//   2. When a bullet's text soft-wraps, every wrapped row starts under the
//      item's text (a hanging indent), not at the left edge under the marker.
// Drives the built desktop app end to end.

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

async function editorLines(): Promise<string[]> {
  return page.evaluate(() =>
    Array.from(document.querySelectorAll('.cm-content .cm-line')).map((l) => l.textContent ?? ''),
  )
}

async function savedNoteContent(token: string): Promise<string | null> {
  return page.evaluate(async (tok) => {
    const rows = await (window as unknown as {
      sync: { db: { all: <T>(sql: string, params?: unknown[]) => Promise<T[]> } }
    }).sync.db.all<{ content: string }>(
      'SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?',
      [`%${tok}%`],
    )
    return rows.length === 1 ? rows[0].content : null
  }, token)
}

// Geometry of the `.cm-line` that contains `token`: the x where the item's
// text starts on its first row, the x where every following (soft-wrapped)
// row starts, and the line box's own left edge. Rows are the client rects of a
// range spanning from the first character of `token` to the end of the line.
async function wrappedRows(token: string): Promise<{ lineLeft: number; textLeft: number; rowLefts: number[] }> {
  return page.evaluate((tok) => {
    const line = Array.from(document.querySelectorAll<HTMLElement>('.cm-content .cm-line')).find((l) => (l.textContent ?? '').includes(tok))
    if (!line) throw new Error(`no editor line contains ${tok}`)
    const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT)
    let start: Text | null = null
    for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
      if (node.data.includes(tok)) { start = node; break }
    }
    if (!start) throw new Error(`token ${tok} is split across text nodes`)
    const range = document.createRange()
    range.setStart(start, start.data.indexOf(tok))
    range.setEndAfter(line.lastChild!)
    const rows = new Map<number, number>()
    for (const rect of Array.from(range.getClientRects())) {
      if (rect.width <= 0) continue
      const top = Math.round(rect.top)
      rows.set(top, Math.min(rows.get(top) ?? Infinity, rect.left))
    }
    const rowLefts = Array.from(rows.entries()).sort((a, b) => a[0] - b[0]).map(([, left]) => left)
    return { lineLeft: line.getBoundingClientRect().left, textLeft: rowLefts[0], rowLefts }
  }, token)
}

const LONG = 'the quick brown fox jumps over the lazy dog and keeps running across the field until the sun goes down behind the hills'

test('Enter continues a nested bullet at the same indentation', async () => {
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const token = `enter-${Date.now().toString(36)}`
  await page.keyboard.type(`- outer ${token}`)
  await page.keyboard.press('Enter')
  await page.keyboard.press('Tab')
  await page.keyboard.type('nested one')
  await page.keyboard.press('Enter')
  await page.keyboard.type('nested two')
  await page.keyboard.press('Enter')
  await page.keyboard.press('Tab')
  await page.keyboard.type('deeper')
  await page.keyboard.press('Enter')
  await page.keyboard.type('deeper two')

  // `•` is strata's bullet widget on lines the cursor is not on; Tab nests
  // by four spaces (WAB-227).
  expect(await editorLines()).toEqual([
    `• outer ${token}`,
    '    • nested one',
    '    • nested two',
    '        • deeper',
    '        - deeper two',
  ])
  await expect.poll(() => savedNoteContent(token), { timeout: 15_000 }).toBe(
    `- outer ${token}\n    - nested one\n    - nested two\n        - deeper\n        - deeper two`,
  )
})

test('wrapped rows of a bullet start under its text, not under the marker', async () => {
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const stamp = Date.now().toString(36)
  const lines = [
    `- first-${stamp} ${LONG}`,
    `  - nested-${stamp} ${LONG}`,
    `  - [ ] task-${stamp} ${LONG}`,
    `1. ordered-${stamp} ${LONG}`,
    `plain-${stamp} ${LONG}`,
  ]
  // Enter auto-continues list markup; select that prefix back to the line
  // start (Shift+Home stops at the indentation first) and type the raw line.
  for (const [i, line] of lines.entries()) {
    if (i > 0) {
      await page.keyboard.press('Enter')
      await page.keyboard.press('Shift+Home')
      await page.keyboard.press('Shift+Home')
    }
    await page.keyboard.type(line)
  }
  if (process.env.WAB229_SCREENSHOT) await page.screenshot({ path: process.env.WAB229_SCREENSHOT })

  // The cursor sits on the plain paragraph: every list line shows its widget.
  for (const item of [`first-${stamp}`, `nested-${stamp}`, `task-${stamp}`, `ordered-${stamp}`]) {
    const rows = await wrappedRows(item)
    expect(rows.rowLefts.length, `${item} should soft-wrap`).toBeGreaterThanOrEqual(2)
    expect(rows.textLeft, `${item} text starts after its marker`).toBeGreaterThan(rows.lineLeft + 10)
    for (const left of rows.rowLefts.slice(1)) {
      expect(Math.abs(left - rows.textLeft), `${item}: wrapped row starts at ${left}, text at ${rows.textLeft}`).toBeLessThanOrEqual(1)
    }
  }

  // A wrapped paragraph that is not a list item keeps starting at the line's edge.
  const plain = await wrappedRows(`plain-${stamp}`)
  expect(plain.rowLefts.length).toBeGreaterThanOrEqual(2)
  for (const left of plain.rowLefts) expect(Math.abs(left - plain.lineLeft)).toBeLessThanOrEqual(1)

  // Moving the cursor onto the nested item swaps its `•` for the raw `- `;
  // the wrapped rows follow the text's new start.
  const nestedLine = page.locator('.cm-content .cm-line', { hasText: `nested-${stamp}` })
  await nestedLine.click()
  await expect.poll(async () => (await editorLines()).find((l) => l.includes(`nested-${stamp}`))).toBe(`  - nested-${stamp} ${LONG}`)
  const nested = await wrappedRows(`nested-${stamp}`)
  expect(nested.rowLefts.length).toBeGreaterThanOrEqual(2)
  for (const left of nested.rowLefts.slice(1)) expect(Math.abs(left - nested.textLeft)).toBeLessThanOrEqual(1)

  // The markdown itself is untouched: a hanging indent is presentation only.
  await expect.poll(() => savedNoteContent(`first-${stamp}`), { timeout: 15_000 }).toBe(lines.join('\n'))

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})

// WAB-241: the hanging indent's negative `text-indent` is inherited by
// strata's inline-block marker widgets (`.cm-list-bullet`, `.cm-list-number`),
// which shifted the `•` / `1.` glyph left out of its own box — past the line's
// edge, too far left of the item text. Each glyph must sit inside its widget
// box, which itself starts at (or after) the line's content edge.
test('list marker glyphs render inside their widget, not shifted left', async () => {
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const stamp = Date.now().toString(36)
  const lines = [`- bullet-${stamp} ${LONG}`, `    - nested-${stamp} short`, `1. ordered-${stamp} ${LONG}`, `plain-${stamp}`]
  for (const [i, line] of lines.entries()) {
    if (i > 0) {
      await page.keyboard.press('Enter')
      await page.keyboard.press('Shift+Home')
      await page.keyboard.press('Shift+Home')
    }
    await page.keyboard.type(line)
  }
  if (process.env.WAB241_SCREENSHOT) await page.screenshot({ path: process.env.WAB241_SCREENSHOT })

  const markers = await page.evaluate((tokens) => tokens.map((tok) => {
    const line = Array.from(document.querySelectorAll<HTMLElement>('.cm-content .cm-line')).find((l) => (l.textContent ?? '').includes(tok))
    const widget = line?.querySelector<HTMLElement>('.cm-list-bullet, .cm-list-number')
    if (!line || !widget?.firstChild) return null
    const range = document.createRange()
    range.selectNodeContents(widget)
    const glyph = range.getBoundingClientRect()
    const box = widget.getBoundingClientRect()
    const content = parseFloat(getComputedStyle(line).paddingLeft) + (parseFloat(getComputedStyle(line).textIndent) || 0)
    return { tok, glyphLeft: glyph.left, glyphRight: glyph.right, boxLeft: box.left, boxRight: box.right, lineEdge: line.getBoundingClientRect().left + content }
  }), [`bullet-${stamp}`, `nested-${stamp}`, `ordered-${stamp}`])

  for (const m of markers) {
    expect(m, 'marker widget rendered').not.toBeNull()
    const { tok, glyphLeft, glyphRight, boxLeft, boxRight, lineEdge } = m!
    expect(boxLeft, `${tok}: widget starts at the line edge`).toBeGreaterThanOrEqual(lineEdge - 1)
    expect(glyphLeft, `${tok}: glyph at ${glyphLeft} left of its box ${boxLeft}`).toBeGreaterThanOrEqual(boxLeft - 1)
    expect(glyphRight, `${tok}: glyph at ${glyphRight} right of its box ${boxRight}`).toBeLessThanOrEqual(boxRight + 1)
  }
  expect(pageErrors).toEqual([])
})
