// WAB-248 — "Refine" turns a note's rough text into formatted markdown with a
// local model (Gemma on WebGPU). The spec swaps in a scripted model through
// `window.__TWOZERO_REFINE_MODEL__` (a 1.4 GB download has no place in e2e) and
// drives what the user sees: the aurora overlay while it loads and streams, the
// Keep / Discard review, the note written only on Keep, ⌘Z undoing it.
// Drives the BUILT app.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

type ScriptedModel = {
  load: (onProgress: (p: { progress: number; text: string }) => void) => Promise<void>
  complete: (messages: { content: string }[], onDelta: (delta: string) => void, signal: AbortSignal) => Promise<string>
}
declare global {
  interface Window {
    sync: { db: { all: (sql: string, params?: unknown[]) => Promise<unknown[]> } }
    __TWOZERO_REFINE_MODEL__?: ScriptedModel
    __releaseRefine?: () => void
    __refinePrompts?: string[]
  }
}

const desktopDir = join(__dirname, '..')
const mainEntry = join(desktopDir, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userDataDir: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []

test.beforeAll(async () => {
  // A missing build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(mainEntry)) {
    throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  }
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({ args: [desktopDir], env: { ...process.env, TWOZERO_USER_DATA_DIR: userDataDir } })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => { if (msg.type() === 'error') consoleErrors.push(msg.text()) })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})

/** Loading holds until the spec releases it, then the reply streams a few characters at a time. */
async function installModel(reply: string) {
  await page.evaluate((text) => {
    window.__refinePrompts = []
    window.__TWOZERO_REFINE_MODEL__ = {
      load: (onProgress) => new Promise((resolve) => { onProgress({ progress: 0.4, text: 'Downloading Gemma · 40%' }); window.__releaseRefine = resolve }),
      async complete(messages, onDelta) {
        window.__refinePrompts!.push(messages[0].content)
        for (let at = 0; at < text.length; at += 6) { onDelta(text.slice(at, at + 6)); await new Promise((r) => setTimeout(r, 5)) }
        return text
      },
    }
  }, reply)
}

test('Refine shows the aurora, streams a formatted version and writes it only on Keep', async () => {
  const token = `wab248${Date.now().toString(36)}`
  const rough = `met w/ sam abt ${token} - need too ship sync first\ntodo ask jess abt settings`
  const refined = `## ${token} meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n`

  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content').first()
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(rough)
  const stored = async () => page.evaluate(async (tok) => ((await window.sync.db.all('SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?', [`%${tok}%`])) as { content: string }[])[0]?.content, token)
  await expect.poll(stored, { timeout: 5_000 }).toBe(rough)

  await installModel(refined)
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()

  // Loading: the aurora rim spins, the pill reports the download, the original shimmers.
  const overlay = page.getByRole('region', { name: 'Refine note' })
  await expect(overlay).toHaveAttribute('data-phase', 'loading')
  await expect(overlay.getByRole('status')).toHaveText('Downloading Gemma · 40%')
  await expect(overlay.locator('.refine-original')).toHaveText(rough)
  const rim = await overlay.evaluate((el) => { const s = getComputedStyle(el, '::before'); return { animation: s.animationName, opacity: s.opacity } })
  expect(rim.animation).toBe('refine-spin')
  await expect.poll(() => overlay.evaluate((el) => getComputedStyle(el, '::before').opacity)).toBe('1')
  await expect(page.getByRole('button', { name: 'Refine note', exact: true })).toHaveAttribute('aria-pressed', 'true')

  // Streaming, then review: the refined note renders in the reading view; the note is untouched until Keep.
  await page.evaluate(() => window.__releaseRefine!())
  const review = page.getByRole('group', { name: 'Review refined note' })
  await expect(review).toBeVisible()
  await expect(review).toContainText('nothing dropped')
  await expect(overlay.locator('.refine-preview')).toContainText('Ask Jess about settings.')
  await expect(overlay.locator('.refine-preview .cm-content')).not.toContainText('▍')
  expect(await stored()).toBe(rough)
  const prompt = (await page.evaluate(() => window.__refinePrompts!))[0]
  expect(prompt).toContain('Fix spelling, grammar')
  expect(prompt.endsWith(rough)).toBe(true)

  await review.getByRole('button', { name: 'Keep' }).click()
  await expect(overlay).toHaveCount(0)
  await expect.poll(stored, { timeout: 5_000 }).toBe(refined)

  // One undo brings the original back.
  await page.keyboard.press('ControlOrMeta+z')
  await expect.poll(stored, { timeout: 5_000 }).toBe(rough)

  // Discard (and Escape) leave the note as it is.
  await installModel('## Something else\n')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await page.evaluate(() => window.__releaseRefine!())
  await review.getByRole('button', { name: 'Discard' }).click()
  await expect(overlay).toHaveCount(0)
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await expect(overlay).toHaveAttribute('data-phase', 'loading')
  await page.keyboard.press('Escape')
  await expect(overlay).toHaveCount(0)
  expect(await stored()).toBe(rough)

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !/Failed to load resource|ERR_CONNECTION_REFUSED/.test(e))).toEqual([])
})
