// WAB-248: "Refine" turns a note's rough text into formatted markdown with a
// local model. The harness bridge's refineModel hands back whatever the spec
// scripts on `window.__TWOZERO_REFINE_MODEL__` (no 1.4 GB download in e2e).
// Covers the first-run install prompt, Settings → Local AI, the aurora overlay,
// a refine that keeps running while you work on another note, Keep / Discard,
// and the second attempt when the first answer comes back unformatted.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

type Script = { installed: boolean; replies: string[]; gateLoad: boolean; forceOnboarding?: boolean }
declare global {
  interface Window {
    __releaseLoad?: () => void
    __refineTemperatures?: (number | undefined)[]
  }
}

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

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
        window.__refineTemperatures!.push(options?.temperature)
        const text = replies.shift() ?? ''
        for (let at = 0; at < text.length; at += 6) { onDelta(text.slice(at, at + 6)); await new Promise((r) => setTimeout(r, 15)) }
        return text
      },
    }
  }, script)
  await app.reload()
}

const A = '24824824-8248-4248-8248-24824824824a'
const B = '24824824-8248-4248-8248-24824824824b'
const rough = 'met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings'
const refined = '## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n'
// What Keep writes: polishMarkdown puts a separator between the main sections.
const kept = refined.replace('\n\n## To do', '\n\n---\n\n## To do')

test('first-launch onboarding offers the model download; Settings shows it and can remove it', async () => {
  const { page } = app
  await scriptModel(page, { installed: false, replies: [], gateLoad: true, forceOnboarding: true })

  const dialog = page.getByRole('dialog', { name: 'Set up Refine' })
  await expect(dialog).toBeVisible()
  await expect(dialog.getByRole('status')).toHaveText('Not installed · 1.4 GB download')
  await dialog.getByRole('button', { name: 'Download (1.4 GB)' }).click()
  await expect(dialog.getByRole('progressbar', { name: 'Model download' })).toHaveAttribute('aria-valuenow', '40')
  await page.evaluate(() => window.__releaseLoad!())
  await expect(dialog.getByRole('status')).toHaveText('Installed · runs on this device')
  await dialog.getByRole('button', { name: 'Get started' }).click()
  await expect(dialog).toHaveCount(0)

  // Answered once: the next launch does not ask again.
  await app.reload()
  await expect(page.getByRole('button', { name: 'Refine note' })).toHaveCount(0) // no note open, but the app is up
  await expect(dialog).toHaveCount(0)

  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('button', { name: 'Local AI', exact: true }).click()
  const status = page.getByRole('status', { name: 'Refine model status' })
  await expect(status).toHaveText('Installed · runs on this device')
  await page.getByRole('button', { name: 'Remove', exact: true }).click()
  await expect(status).toHaveText('Not installed · 1.4 GB download')
  await expect(page.getByRole('button', { name: 'Install', exact: true })).toBeVisible()

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('a refine keeps running in the background while you work on another note', async () => {
  const { page } = app
  await seedNotes(app, [[A, 'Roadmap', rough], [B, 'Groceries', 'milk eggs']])
  await scriptModel(page, { installed: false, replies: [refined], gateLoad: true })
  await expect(page.getByRole('dialog', { name: 'Set up Refine' })).toHaveCount(0) // headless: no prompt

  await page.getByRole('button', { name: 'Roadmap', exact: true }).first().click()
  await expect(page.locator('.cm-content').first()).toContainText('need too ship')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()

  // Loading (the model downloads on the first refine): aurora, pill, shimmering original.
  const overlay = page.getByRole('region', { name: 'Refine note' })
  await expect(overlay).toHaveAttribute('data-phase', 'loading')
  await expect(overlay.getByRole('status')).toHaveText('Downloading Gemma · 40%')
  await expect(overlay.locator('.refine-original')).toHaveText(rough)
  expect(await overlay.evaluate((el) => getComputedStyle(el, '::before').animationName)).toBe('refine-spin')

  // Switch to another note: the refine carries on, its tab shows it.
  await page.getByRole('button', { name: 'Groceries', exact: true }).first().click()
  await expect(overlay).toHaveCount(0)
  await expect(page.getByRole('tab', { name: /Roadmap/ }).getByLabel('Refining')).toBeVisible()
  await page.evaluate(() => window.__releaseLoad!())
  await expect(page.getByRole('status').filter({ hasText: 'Refined “Roadmap” — open the note to review it' })).toBeVisible()
  await expect(page.getByRole('tab', { name: /Roadmap/ }).getByLabel('Refined, waiting for review')).toBeVisible()
  expect(await noteContent(app, A)).toBe(rough)

  // Back on the note: the finished refine waits for review.
  await page.getByRole('tab', { name: /Roadmap/ }).click()
  const review = page.getByRole('group', { name: 'Review refined note' })
  await expect(review).toContainText('links and numbers kept')
  await expect(overlay.locator('.refine-preview')).toContainText('Ask Jess about settings.')
  await review.getByRole('button', { name: 'Keep' }).click()
  await expect(overlay).toHaveCount(0)
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(kept)
  await page.keyboard.press('Meta+z')
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(rough)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('an unformatted first answer gets a second try, and the structured one is kept', async () => {
  const { page } = app
  const blob = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place'
  const plain = 'Went to the market and bought apples and pears, then called Mom about the party on Saturday, and we decided on the park near her place.'
  const structured = '## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.'
  await seedNotes(app, [[A, 'Saturday', blob]])
  await scriptModel(page, { installed: true, replies: [plain, structured], gateLoad: false })

  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  const review = page.getByRole('group', { name: 'Review refined note' })
  await expect(review).toBeVisible()
  expect(await page.evaluate(() => window.__refineTemperatures)).toEqual([0.2, 0.6])
  await review.getByRole('button', { name: 'Keep' }).click()
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(structured.replace('\n\n## Party', '\n\n---\n\n## Party') + '\n')

  // Discard leaves the note alone.
  await scriptModel(page, { installed: true, replies: ['## Something else\n\n- other'], gateLoad: false })
  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await review.getByRole('button', { name: 'Discard' }).click()
  await expect(page.getByRole('region', { name: 'Refine note' })).toHaveCount(0)
  expect(await noteContent(app, A)).toBe(structured.replace('\n\n## Party', '\n\n---\n\n## Party') + '\n')

  expect(app.errors, app.errors.join('\n')).toEqual([])
})
