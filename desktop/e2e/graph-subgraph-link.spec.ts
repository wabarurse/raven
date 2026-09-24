// WAB-251 — right-click a note's node on the graph for "Copy link": the link
// to that note's local graph on the web (/share/graph/{uuid}). The page exists
// only for a PUBLISHED note (the server 404s a private one), so the action
// copies for a public note and explains itself for a private one. Node
// positions are recovered from the canvas (arc + fillText, as the other graph
// specs do) so the right-click really lands on the node. Drives the BUILT app.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

declare global {
  interface Window {
    sync: { db: { all: (sql: string, params?: unknown[]) => Promise<unknown[]> } }
  }
}

type Positions = Record<string, { x: number; y: number }>

const desktopDir = join(__dirname, '..')
const mainEntry = join(desktopDir, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userDataDir: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []

test.beforeAll(async () => {
  if (!existsSync(mainEntry)) {
    throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  }
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [desktopDir],
    env: { ...process.env, TWOZERO_USER_DATA_DIR: userDataDir },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})

async function createNote(title: string, body: string): Promise<void> {
  await page.getByRole('button', { name: '+ New' }).click()
  const titleField = page.getByRole('textbox', { name: 'Note title' })
  await expect(titleField).toHaveValue(/^new note \(\d+\)$/)
  await titleField.fill(title)
  await titleField.press('Enter')
  const editor = page.locator('.cm-content')
  await editor.click()
  await page.keyboard.type(body)
  await expect.poll(() => page.evaluate(async (t) => (await window.sync.db.all('SELECT id FROM notes WHERE is_deleted = 0 AND title = ?', [t])).length, title)).toBe(1)
}

/** Screen position of every labelled node, read from the frames painted from now on. */
async function nodePositions(): Promise<Positions> {
  await page.evaluate(() => { (window as unknown as { __positions: Positions }).__positions = {} })
  await page.waitForTimeout(700)
  return page.evaluate(() => (window as unknown as { __positions: Positions }).__positions)
}

test('right-click a graph node to copy the link to its subgraph page', async () => {
  const tok = Date.now().toString(36)
  const shared = `shared-${tok}`
  const hidden = `hidden-${tok}`

  // Two notes, the second linking to the first, so both sit on the graph.
  await createNote(shared, `about ${shared}`)
  await createNote(hidden, `see`)
  const editor = page.locator('.cm-content')
  await editor.click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(` [[${shared}`)
  await page.getByRole('option', { name: shared, exact: true }).click()
  await expect.poll(() => page.evaluate(async (t) => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE title = ?', [t]))[0]?.content, hidden)).toContain(`[[${shared}]]`)

  // Publish the first one (the second stays private).
  await page.getByRole('complementary', { name: 'Note files' }).getByText(shared, { exact: true }).click()
  await expect(page.getByRole('textbox', { name: 'Note title' })).toHaveValue(shared)
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Make public', exact: true }).click()
  const row = async (title: string) => (await page.evaluate(async (t) => (await window.sync.db.all('SELECT id, is_public FROM notes WHERE title = ?', [t])) as { id: string; is_public: number }[], title))[0]
  await expect.poll(async () => (await row(shared)).is_public, { timeout: 5_000 }).toBe(1)
  expect((await row(hidden)).is_public).toBe(0)
  const sharedId = (await row(shared)).id

  // Labels are painted on the canvas, so node screen positions come from the arc + fillText pair.
  await page.evaluate(() => {
    const w = window as unknown as { __positions: Positions }
    w.__positions = {}
    const arcs = new WeakMap<CanvasRenderingContext2D, { x: number; y: number }>()
    const arc = CanvasRenderingContext2D.prototype.arc
    CanvasRenderingContext2D.prototype.arc = function (x, y, radius, start, end, counter) { arcs.set(this, { x, y }); arc.call(this, x, y, radius, start, end, counter) }
    const fillText = CanvasRenderingContext2D.prototype.fillText
    CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
      const center = arcs.get(this), rect = this.canvas.getBoundingClientRect()
      if (center && rect.width > 0) {
        const transform = this.getTransform(), ratio = this.canvas.width / rect.width
        w.__positions[String(text)] = { x: rect.left + (transform.a * center.x + transform.c * center.y + transform.e) / ratio, y: rect.top + (transform.b * center.x + transform.d * center.y + transform.f) / ratio }
      }
      if (maxWidth === undefined) fillText.call(this, text, x, y); else fillText.call(this, text, x, y, maxWidth)
    }
  })

  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
  // Let the simulation settle so the node stays put under the pointer.
  await page.waitForTimeout(6_000)
  const positions = await nodePositions()
  expect(Object.keys(positions)).toEqual(expect.arrayContaining([shared, hidden]))

  const saved = await app.evaluate(({ clipboard }) => clipboard.readText())
  try {
    await app.evaluate(({ clipboard }) => clipboard.writeText('subgraph-copy-pending'))

    // A public note: the menu copies its subgraph link.
    await page.mouse.move(positions[shared].x, positions[shared].y)
    await page.waitForTimeout(200)
    await page.mouse.click(positions[shared].x, positions[shared].y, { button: 'right' })
    const menu = page.getByRole('menu', { name: shared })
    await expect(menu).toBeVisible()
    await menu.getByRole('menuitem', { name: 'Copy link', exact: true }).click()
    await expect(menu).toBeHidden()
    await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText()), { timeout: 5_000 })
      .toBe(`http://localhost:8080/share/graph/${sharedId}`)
    await expect(page.getByText('Link copied', { exact: true })).toBeVisible()

    // A private note: nothing is copied, and the menu says why.
    await app.evaluate(({ clipboard }) => clipboard.writeText('subgraph-copy-pending'))
    const fresh = await nodePositions()
    await page.mouse.move(fresh[hidden].x, fresh[hidden].y)
    await page.waitForTimeout(200)
    await page.mouse.click(fresh[hidden].x, fresh[hidden].y, { button: 'right' })
    const privateMenu = page.getByRole('menu', { name: hidden })
    await expect(privateMenu).toBeVisible()
    await privateMenu.getByRole('menuitem', { name: 'Copy link', exact: true }).click()
    await expect(page.getByText(/private.*make it public/i)).toBeVisible()
    expect(await app.evaluate(({ clipboard }) => clipboard.readText())).toBe('subgraph-copy-pending')

    // Escape dismisses the menu without copying.
    const again = await nodePositions()
    await page.mouse.move(again[shared].x, again[shared].y)
    await page.waitForTimeout(200)
    await page.mouse.click(again[shared].x, again[shared].y, { button: 'right' })
    await expect(page.getByRole('menu', { name: shared })).toBeVisible()
    await page.keyboard.press('Escape')
    await expect(page.getByRole('menu')).toHaveCount(0)
    expect(await app.evaluate(({ clipboard }) => clipboard.readText())).toBe('subgraph-copy-pending')
  } finally {
    await app.evaluate(({ clipboard }, text) => clipboard.writeText(text), saved)
  }

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
  const fatalConsole = consoleErrors.filter((m) => !/sync|fetch|ECONNREFUSED|Failed to load resource|net::ERR/i.test(m))
  expect(fatalConsole, `console.error(s): ${fatalConsole.join('\n')}`).toEqual([])
})
