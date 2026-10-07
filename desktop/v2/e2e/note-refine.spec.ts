// WAB-248: "Refine" turns a note's rough text into formatted markdown with
// Claude Haiku over the user's API key. The harness bridge's refine model is
// whatever the spec scripts on `window.__TWOZERO_REFINE_MODEL__` (no Anthropic
// call in e2e). Covers Settings → Refine (save a key, check it, a key that is
// refused, remove it), a refine without a key, the in-place shimmer, a refine
// that keeps running while you work on another note, the result landing in
// the note (editable), Revert, one call per refine with the rules as the
// system message, and a highlighted selection refining on its own.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

type Script = { installed: boolean; replies: string[]; gateLoad: boolean; refuseKey?: string }
declare global {
  interface Window {
    __releaseLoad?: () => void
    /** Every completion asked for: the messages' roles, and the last (user) message. */
    __refineCalls?: { roles: string[]; prompt: string }[]
    __native: { apiKeys: string[] }
  }
}

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

/** Install a scripted model before the app boots (so startup sees it), then reload. */
async function scriptModel(page: Page, script: Script) {
  await page.addInitScript((s: Script) => {
    // Survives the spec's reloads, like the key file on disk.
    let key: string | null = s.installed ? 'sk-ant-scripted' : localStorage.getItem('fake.key')
    const setKey = (value: string | null) => { key = value; if (value === null) localStorage.removeItem('fake.key'); else localStorage.setItem('fake.key', value) }
    const replies = [...s.replies]
    let gate: Promise<void> = Promise.resolve()
    window.__refineCalls = []
    ;(window as unknown as { __TWOZERO_REFINE_MODEL__: unknown }).__TWOZERO_REFINE_MODEL__ = {
      name: 'Claude Haiku 5.5',
      isInstalled: async () => key !== null,
      remove: async () => setKey(null),
      setApiKey: async (value: string) => setKey(value),
      async load(onProgress: (p: { progress: number; text: string }) => void) {
        if (key === null) throw new Error('Add your Anthropic API key in Settings → Refine.')
        if (s.gateLoad) gate = new Promise((resolve) => (window.__releaseLoad = resolve))
        onProgress({ progress: 0, text: 'Checking your API key…' })
        await gate
        if (key === s.refuseKey) throw new Error('Anthropic did not accept that API key.')
      },
      async complete(messages: { role: string; content: string }[], onDelta: (d: string) => void) {
        window.__refineCalls!.push({ roles: messages.map((m) => m.role), prompt: messages.at(-1)!.content })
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
// What lands in the note: polishMarkdown puts a separator between the main sections and drops the blank lines.
// (lowercase notes stay lowercase: restoreCasing puts back the author's casing)
const kept = '## roadmap meeting with sam\n- we need to ship **sync** first.\n---\n## to do\n- [ ] ask jess about settings.\n'

test('Settings → Refine takes an API key, checks it, refuses a bad one, and can forget it', async () => {
  const { page } = app
  await scriptModel(page, { installed: false, replies: [], gateLoad: true, refuseKey: 'sk-ant-bad' })

  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('button', { name: 'Refine', exact: true }).click()
  const status = page.getByRole('status', { name: 'Refine status' })
  await expect(status).toHaveText('No API key yet')
  const input = page.getByLabel('Anthropic API key')
  await expect(input).toHaveAttribute('type', 'password')
  await expect(page.getByRole('button', { name: 'Save', exact: true })).toBeDisabled()

  // A key that Anthropic refuses: the status says so, the field stays.
  await input.fill('sk-ant-bad')
  await page.getByRole('button', { name: 'Save', exact: true }).click()
  await expect(status).toHaveText('Checking your API key…')
  await page.evaluate(() => window.__releaseLoad!())
  await expect(status).toHaveText('Could not use that key: Anthropic did not accept that API key.')
  await expect(input).toBeVisible()

  // A good one: checked, then ready; the key went to the native side and never came back to the field.
  await input.fill('sk-ant-good')
  await page.getByRole('button', { name: 'Save', exact: true }).click()
  await page.evaluate(() => window.__releaseLoad!())
  await expect(status).toHaveText('Ready · Claude Haiku 5.5 through your API key')
  await expect(input).toHaveCount(0)
  expect(await page.evaluate(() => window.__native.apiKeys)).toEqual(['sk-ant-bad', 'sk-ant-good'])

  // Remembered across launches; Remove key forgets it.
  await app.reload()
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await page.getByRole('button', { name: 'Refine', exact: true }).click()
  await expect(status).toHaveText('Ready · Claude Haiku 5.5 through your API key')
  await page.getByRole('button', { name: 'Remove key', exact: true }).click()
  await expect(status).toHaveText('No API key yet')
  await expect(page.getByLabel('Anthropic API key')).toBeVisible()

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('a refine without a key says where to add one', async () => {
  const { page } = app
  await seedNotes(app, [[A, 'Roadmap', rough]])
  await scriptModel(page, { installed: false, replies: [], gateLoad: false })
  await expect(page.getByRole('dialog')).toHaveCount(0) // no first-run prompt any more

  await page.getByRole('button', { name: 'Roadmap', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await expect(page.getByRole('alert').locator('p')).toHaveText('Add your Anthropic API key in Settings → Refine.')
  expect(await noteContent(app, A)).toBe(rough)
  await page.getByRole('button', { name: 'Close', exact: true }).click()
  await expect(page.getByRole('alert')).toHaveCount(0)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('a refine keeps running in the background while you work on another note', async () => {
  const { page } = app
  await seedNotes(app, [[A, 'Roadmap', rough], [B, 'Groceries', 'milk eggs']])
  await scriptModel(page, { installed: true, replies: [refined], gateLoad: true })

  await page.getByRole('button', { name: 'Roadmap', exact: true }).first().click()
  await expect(page.locator('.cm-content').first()).toContainText('need too ship')
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()

  // Loading (the key is checked on the first refine): the pill says so and the whole note shimmers in place.
  const pill = page.locator('.refine-pill')
  await expect(pill).toHaveAttribute('data-phase', 'loading')
  await expect(pill).toHaveText(/Checking your API key…/)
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
  await expect(page.getByRole('status').filter({ hasText: 'Refined “Roadmap” — it’s in the note' })).toBeVisible()
  await expect(page.getByRole('tab', { name: /Roadmap/ }).getByLabel('Refined', { exact: true })).toBeVisible()
  expect(await noteContent(app, A)).toBe(rough)

  // Back on the note: the refined text is already in it, editable at once; Revert puts the original back.
  await page.getByRole('tab', { name: /Roadmap/ }).click()
  const done = page.getByRole('group', { name: 'Refined' })
  await expect(done).toBeVisible()
  await expect(done.getByRole('button', { name: 'Keep' })).toHaveCount(0)
  await expect(page.locator('.cm-refining')).toHaveCount(0)
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(kept)
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' now')
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(kept + ' now')
  await done.getByRole('button', { name: 'Revert' }).click()
  await expect(done).toHaveCount(0)
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(rough)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('one call per refine, the rules as the system message; Refine again, then Revert', async () => {
  const { page } = app
  const blob = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place'
  const structured = '## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.'
  const structuredKept = '## market\n- went to the market and bought apples and pears.\n---\n## party\n- called mom about the party on saturday; we decided on the park near her place.\n'
  await seedNotes(app, [[A, 'Saturday', blob]])
  await scriptModel(page, { installed: true, replies: [structured], gateLoad: false })

  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await expect(page.locator('.refine-pill')).toHaveText(/Refining with Claude Haiku 5.5…|Checking your API key…/)
  const done = page.getByRole('group', { name: 'Refined' })
  await expect(done).toBeVisible()
  const calls = await page.evaluate(() => window.__refineCalls)
  expect(calls).toHaveLength(1)
  expect(calls![0].roles).toEqual(['system', 'user'])
  expect(calls![0].prompt.endsWith(blob)).toBe(true)
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(structuredKept)

  // Refine again, then Revert: the note is back to what it was.
  await scriptModel(page, { installed: true, replies: ['## Something else\n\n- other'], gateLoad: false })
  await page.getByRole('button', { name: 'Saturday', exact: true }).first().click()
  await page.getByRole('button', { name: 'Refine note', exact: true }).click()
  await done.getByRole('button', { name: 'Revert' }).click()
  await expect(done).toHaveCount(0)
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe(structuredKept)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})

test('highlighted text refines on its own; the rest of the note is untouched', async () => {
  const { page } = app
  const list = 'milk eggs bread and also call the dentist tomorrow about the appointment'
  const refinedList = '- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment'
  await seedNotes(app, [[A, 'Errands', 'keep this line\n' + list]])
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
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe('keep this line\n' + refinedList)
  // Only the highlighted text went to the model.
  const prompt = (await page.evaluate(() => window.__refineCalls))![0].prompt
  expect(prompt).toContain(list)
  expect(prompt).not.toContain('keep this line')

  await done.getByRole('button', { name: 'Revert' }).click()
  await expect.poll(() => noteContent(app, A), { timeout: 5_000 }).toBe('keep this line\n' + list)

  expect(app.errors, app.errors.join('\n')).toEqual([])
})
