// WAB-248 — "Refine" turns a note's rough text into formatted markdown with a
// local model (Gemma on WebGPU). The spec swaps in a scripted model through
// `window.__TWOZERO_REFINE_MODEL__` (a 1.5 GB download has no place in e2e).
// Covers the first-run install prompt, Settings → Local AI, the in-place shimmer,
// a refine that keeps running while you work on another note, Keep / Discard /
// ⌘Z, and the second attempt when the first answer comes back unformatted.
// Same scenarios as desktop/v2/e2e/note-refine.spec.ts. Drives the BUILT app.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

type Script = { installed: boolean; replies: string[]; gateLoad: boolean; forceOnboarding?: boolean }
declare global {
  interface Window {
    sync: { db: { all: (sql: string, params?: unknown[]) => Promise<unknown[]>; run: (sql: string, params?: unknown[]) => Promise<unknown> } }
    __releaseLoad?: () => void
    __refineTemperatures?: (number | undefined)[]
    __refinePrompt?: string
  }
}

const desktopDir = join(__dirname, '..')
const mainEntry = join(desktopDir, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userDataDir: string
let stubApi: Server | null = null
const pageErrors: string[] = []

test.beforeAll(async () => {
  // A missing build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(mainEntry)) throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  stubApi = await startStubApi(8080)
})
test.beforeEach(async () => {
  pageErrors.length = 0
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  app = await electron.launch({ args: [desktopDir], env: { ...process.env, TWOZERO_USER_DATA_DIR: userDataDir } })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  await page.waitForLoadState('domcontentloaded')
})
test.afterEach(async () => {
  await app?.close()
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})
test.afterAll(async () => { await stopStubApi(stubApi) })

async function seedNotes(rows: [id: string, title: string, content: string][]) {
  await page.getByRole('button', { name: '+ New' }).waitFor()
  await page.evaluate(async (notes) => {
    const now = new Date().toISOString()
    for (const [id, title, body] of notes) await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, body, now, now])
  }, rows)
  await page.reload(); await page.waitForLoadState('domcontentloaded')
}
const noteContent = (id: string) => page.evaluate(async (noteId) => ((await window.sync.db.all('SELECT content FROM notes WHERE id = ?', [noteId])) as { content: string }[])[0]?.content, id)

/** Install a scripted model before the app boots (so startup sees it), then reload. */
async function scriptModel(page: Page, script: Script) {
  await page.addInitScript((s: Script) => {
    if (s.forceOnboarding) localStorage.setItem('twozero.refine.forceOnboarding', '1')
    // Survives the spec's reloads, like weights on disk.
    let installed = s.installed || localStorage.getItem('fake.installed') === '1'
    const setInstalled = (value: boolean) => { installed = value; localStorage.setItem('fake.installed', value ? '1' : '0') }
    const replies = [...s.replies]
    let gate: Promise<void> = Promise.resolve()
    window.__refineTemperatures = []
    window.__refinePrompt = ''
    ;(window as unknown as { __TWOZERO_REFINE_MODEL__: unknown }).__TWOZERO_REFINE_MODEL__ = {
      isInstalled: async () => installed,
      remove: async () => setInstalled(false),
      async load(onProgress: (p: { progress: number; text: string }) => void) {
        if (installed) return
        if (s.gateLoad) gate = new Promise((resolve) => (window.__releaseLoad = resolve))
        onProgress({ progress: 0.4, text: 'Downloading Gemma · 40%' })
        await gate
        setInstalled(true)
      },
      async complete(_messages: unknown, onDelta: (d: string) => void, _signal: AbortSignal, options?: { temperature?: number }) {
        const prompt = (_messages as { content: string }[])[0].content
        // Pass one is the proofread: hand the text back unchanged, as a model with nothing to fix would.
        if (prompt.startsWith('Rewrite this text with correct spelling')) {
          const asIs = prompt.slice(prompt.indexOf('Text:\n') + 6)
          onDelta(asIs)
          return asIs
        }
        window.__refineTemperatures!.push(options?.temperature)
        window.__refinePrompt = prompt
        const text = replies.shift() ?? ''
        for (let at = 0; at < text.length; at += 6) { onDelta(text.slice(at, at + 6)); await new Promise((r) => setTimeout(r, 15)) }
        return text
      },
    }
  }, script)
  await page.reload(); await page.waitForLoadState('domcontentloaded')
}

const A = '24824824-8248-4248-8248-24824824824a'
const B = '24824824-8248-4248-8248-24824824824b'
const rough = 'met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings'
const refined = '## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n'
// What lands in the note: polishMarkdown puts a separator between the main sections and drops the blank lines.
// (lowercase notes stay lowercase: restoreCasing puts back the author's casing)
const kept = '## roadmap meeting with sam\n- we need to ship **sync** first.\n---\n## to do\n- [ ] ask jess about settings.\n'

test('first-launch onboarding offers the model download; Settings shows it and can remove it', async () => {
    await scriptModel(page, { installed: false, replies: [], gateLoad: true, forceOnboarding: true })

  const dialog = page.getByRole('dialog', { name: 'Set up Refine' })
  await expect(dialog).toBeVisible()
  await expect(dialog.getByRole('status')).toHaveText('Not installed · 1.5 GB download')
  await dialog.getByRole('button', { name: 'Download (1.5 GB)' }).click()
  await expect(dialog.getByRole('progressbar', { name: 'Model download' })).toHaveAttribute('aria-valuenow', '40')
  await page.evaluate(() => window.__releaseLoad!())
  await expect(dialog.getByRole('status')).toHaveText('Installed · runs on this device')
  await dialog.getByRole('button', { name: 'Get started' }).click()
  await expect(dialog).toHaveCount(0)

  // Answered once: the next launch does not ask again.
  await page.reload(); await page.waitForLoadState('domcontentloaded')
  await expect(page.getByRole('button', { name: 'Refine note' })).toHaveCount(0) // no note open, but the app is up
  await expect(dialog).toHaveCount(0)

  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  const status = page.getByRole('status', { name: 'Refine model status' })
  await expect(status).toHaveText('Installed · runs on this device')
  await page.getByRole('button', { name: 'Remove', exact: true }).click()
  await expect(status).toHaveText('Not installed · 1.5 GB download')
  await expect(page.getByRole('button', { name: 'Install', exact: true })).toBeVisible()

  expect(pageErrors).toEqual([])
})

test('a refine keeps running in the background while you work on another note', async () => {
    await seedNotes([[A, 'Roadmap', rough], [B, 'Groceries', 'milk eggs']])
  await scriptModel(page, { installed: false, replies: [refined], gateLoad: true })
  await expect(page.getByRole('dialog', { name: 'Set up Refine' })).toHaveCount(0) // headless: no prompt

  await page.getByRole('button', { name: 'Roadmap', exact: true }).first().click()
  await expect(page.locator('.cm-content').first()).toContainText('need too ship')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()

  // Loading (the model downloads on the first refine): the pill says so and the whole note shimmers in place.
  const pill = page.locator('.refine-pill')
  await expect(pill).toHaveAttribute('data-phase', 'loading')
  await expect(pill).toHaveText(/Downloading Gemma · 40%/)
  const shimmer = page.locator('.cm-refining')
  await expect(shimmer.first()).toBeVisible()
  expect((await shimmer.allInnerTexts()).join('\n')).toBe(rough)
  expect(await shimmer.first().evaluate((el) => getComputedStyle(el).animationName)).toBe('refine-skeleton')

  // Switch to another note: the refine carries on, its tab shows it.
  await page.getByRole('button', { name: 'Groceries', exact: true }).first().click()
  await expect(pill).toHaveCount(0)
  await expect(page.locator('.cm-refining')).toHaveCount(0)
  await expect(page.getByRole('tab', { name: /Roadmap/ }).getByLabel('Refining')).toBeVisible()
  await page.evaluate(() => window.__releaseLoad!())
  await expect(page.getByText('Refined “Roadmap” — it’s in the note')).toBeVisible()
  await expect(page.getByRole('tab', { name: /Roadmap/ }).getByLabel('Refined', { exact: true })).toBeVisible()
  expect(await noteContent(A)).toBe(rough)

  // Back on the note: the refined text is already in it, editable at once; Revert puts the original back.
  await page.getByRole('tab', { name: /Roadmap/ }).click()
  const done = page.getByRole('group', { name: 'Refined' })
  await expect(done).toBeVisible()
  await expect(done.getByRole('button', { name: 'Keep' })).toHaveCount(0)
  await expect(page.locator('.cm-refining')).toHaveCount(0)
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe(kept)
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' now')
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe(kept + ' now')
  await done.getByRole('button', { name: 'Revert' }).click()
  await expect(done).toHaveCount(0)
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe(rough)

  expect(pageErrors).toEqual([])
})

test('an unformatted first answer gets a second try; the structured one lands in the note', async () => {
    const blob = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place'
  const plain = 'Went to the market and bought apples and pears, then called Mom about the party on Saturday, and we decided on the park near her place.'
  const structured = '## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.'
  const structuredKept = '## market\n- went to the market and bought apples and pears.\n---\n## party\n- called mom about the party on saturday; we decided on the park near her place.\n'
  await seedNotes([[A, 'Saturday', blob]])
  await scriptModel(page, { installed: true, replies: [plain, structured], gateLoad: false })

  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  const done = page.getByRole('group', { name: 'Refined' })
  await expect(done).toBeVisible()
  expect(await page.evaluate(() => window.__refineTemperatures)).toEqual([0.2, 0.6])
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe(structuredKept)

  // Refine again, then Revert: the note is back to what it was.
  await scriptModel(page, { installed: true, replies: ['## Something else\n\n- other'], gateLoad: false })
  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await done.getByRole('button', { name: 'Revert' }).click()
  await expect(done).toHaveCount(0)
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe(structuredKept)

  expect(pageErrors).toEqual([])
})

test('highlighted text refines on its own; the rest of the note is untouched', async () => {
  
  const list = 'milk eggs bread and also call the dentist tomorrow about the appointment'
  const refinedList = '- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment'
  await seedNotes([[A, 'Errands', 'keep this line\n' + list]])
  await scriptModel(page, { installed: true, replies: [refinedList], gateLoad: false })

  await page.getByRole('button', { name: 'Errands', exact: true }).first().click()
  const editor = page.locator('.cm-content').first()
  await expect(editor).toContainText('milk eggs bread')
  // Highlight the last line only.
  await editor.click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.press('Shift+Home')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()

  // Only the highlighted line shimmers; "keep this line" stays as it is.
  const shimmering = page.locator('.cm-refining')
  await expect(shimmering.first()).toBeVisible()
  expect((await shimmering.allInnerTexts()).join('')).toBe(list)

  const done = page.getByRole('group', { name: 'Refined' })
  await expect(done).toBeVisible()
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe('keep this line\n' + refinedList)
  // Only the highlighted text went to the model.
  expect(await page.evaluate(() => window.__refinePrompt)).toContain(list)
  expect(await page.evaluate(() => window.__refinePrompt)).not.toContain('keep this line')

  await done.getByRole('button', { name: 'Revert' }).click()
  await expect.poll(() => noteContent(A), { timeout: 5_000 }).toBe('keep this line\n' + list)

  expect(pageErrors).toEqual([])
})
