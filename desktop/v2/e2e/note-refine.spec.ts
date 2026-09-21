// WAB-248 port: "Refine" turns a note's rough text into formatted markdown with
// a local model. The harness bridge's refineModel hands back whatever the spec
// scripts on `window.__TWOZERO_REFINE_MODEL__` (no 1.4 GB download in e2e):
// the aurora overlay while it loads and streams, the Keep / Discard review,
// the note written only on Keep, ⌘Z undoing it.
import { expect, test } from '@playwright/test'
import type { RefineModel } from '@notes-engine/refine'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

declare global {
  interface Window {
    __TWOZERO_REFINE_MODEL__?: RefineModel
    __releaseRefine?: () => void
  }
}

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

async function installModel(reply: string) {
  await app.page.evaluate((text) => {
    window.__TWOZERO_REFINE_MODEL__ = {
      load: (onProgress) => new Promise((resolve) => { onProgress({ progress: 0.4, text: 'Downloading Gemma · 40%' }); window.__releaseRefine = resolve }),
      async complete(_messages, onDelta) {
        for (let at = 0; at < text.length; at += 6) { onDelta(text.slice(at, at + 6)); await new Promise((r) => setTimeout(r, 5)) }
        return text
      },
    }
  }, reply)
}

test('Refine shows the aurora, streams a formatted version and writes it only on Keep', async () => {
  const { page } = app
  const id = '24824824-8248-4248-8248-248248248248'
  const rough = 'met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings'
  const refined = '## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n'
  await seedNotes(app, [[id, 'Roadmap', rough]])
  await page.getByRole('button', { name: 'Roadmap', exact: true }).first().click()
  await expect(page.locator('.cm-content').first()).toContainText('need too ship')

  await installModel(refined)
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  const overlay = page.getByRole('region', { name: 'Refine note' })
  await expect(overlay).toHaveAttribute('data-phase', 'loading')
  await expect(overlay.getByRole('status')).toHaveText('Downloading Gemma · 40%')
  await expect(overlay.locator('.refine-original')).toHaveText(rough)
  expect(await overlay.evaluate((el) => getComputedStyle(el, '::before').animationName)).toBe('refine-spin')

  await page.evaluate(() => window.__releaseRefine!())
  const review = page.getByRole('group', { name: 'Review refined note' })
  await expect(review).toContainText('nothing dropped')
  await expect(overlay.locator('.refine-preview')).toContainText('Ask Jess about settings.')
  expect(await noteContent(app, id)).toBe(rough)

  await review.getByRole('button', { name: 'Keep' }).click()
  await expect(overlay).toHaveCount(0)
  await expect.poll(() => noteContent(app, id), { timeout: 5_000 }).toBe(refined)
  await page.keyboard.press('Meta+z')
  await expect.poll(() => noteContent(app, id), { timeout: 5_000 }).toBe(rough)

  // Discard leaves the note as it is.
  await installModel('## Something else\n')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await page.evaluate(() => window.__releaseRefine!())
  await review.getByRole('button', { name: 'Discard' }).click()
  await expect(overlay).toHaveCount(0)
  expect(await noteContent(app, id)).toBe(rough)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})
