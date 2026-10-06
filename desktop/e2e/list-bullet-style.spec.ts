import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'

// Bullets alternate solid / hollow with nesting depth: a top-level bullet is
// solid, one tab in is hollow, two tabs in is solid again, and so on.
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

// How the bullet on the line containing `token` is painted: `fill` is the
// glyph's own colour, `stroke` the width of its outline. A solid bullet is a
// filled glyph with no outline; a hollow one is the outline alone.
async function bullet(token: string): Promise<{ fill: string; stroke: string; strokeColor: string; width: number }> {
  return page.evaluate((tok) => {
    const line = Array.from(document.querySelectorAll<HTMLElement>('.cm-content .cm-line')).find((l) => (l.textContent ?? '').includes(tok))
    const dot = line?.querySelector<HTMLElement>('.cm-list-bullet')
    if (!dot) throw new Error(`no bullet on the line containing ${tok}`)
    const style = getComputedStyle(dot)
    return { fill: style.color, stroke: style.webkitTextStrokeWidth, strokeColor: style.webkitTextStrokeColor, width: dot.getBoundingClientRect().width }
  }, token)
}

const TRANSPARENT = 'rgba(0, 0, 0, 0)'

test('bullets alternate solid and hollow with each level of nesting', async () => {
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()

  const stamp = Date.now().toString(36)
  // Enter keeps the indentation, so each Tab nests one level deeper.
  for (let depth = 0; depth < 4; depth++) {
    if (depth) {
      await page.keyboard.press('Enter')
      await page.keyboard.press('Tab')
    }
    await page.keyboard.type(`- depth${depth}-${stamp}`.slice(depth ? 2 : 0))
  }
  await page.keyboard.press('Enter')
  await page.keyboard.type('cursor line') // park the cursor here so the four bullets above render as widgets
  await page.keyboard.press('Shift+Tab')

  const [zero, one, two, three] = await Promise.all([0, 1, 2, 3].map((depth) => bullet(`depth${depth}-${stamp}`)))

  for (const solid of [zero, two]) {
    expect(solid.fill).not.toBe(TRANSPARENT)
    expect(solid.stroke).toBe('0px')
  }
  for (const hollow of [one, three]) {
    expect(hollow.fill).toBe(TRANSPARENT)
    expect(hollow.stroke).toBe('1px')
    // Outlined in the colour the solid bullet is filled with.
    expect(hollow.strokeColor).toBe(zero.fill)
    // Same box as a solid bullet, so the text after it does not shift.
    expect(hollow.width).toBeCloseTo(zero.width, 1)
  }

  // Un-nesting a hollow bullet makes it solid.
  await page.getByText(`depth1-${stamp}`).click()
  await page.keyboard.press('Shift+Tab')
  await page.getByText('cursor line').click()
  await expect.poll(async () => (await bullet(`depth1-${stamp}`)).fill).toBe(zero.fill)

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
