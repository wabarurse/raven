// Core notes parity with v1 (desktop/e2e/notes-core.spec.ts): view modes,
// transclusion, math, comments, heading links, rename-safe references,
// backlinks in the status bar, split, search and the local graph.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, setNoteMode, type App } from './harness'

const fixture = '# Formatting\n\n**Bold**, *italic*, ~~strike~~, ==highlight== and `inline code`.\n\n- [ ] First task\n\n> [!info] Callout\n> Helpful text.\n\n| Feature | Value |\n| --- | --- |\n| Mobile | Test |\n\n[[TZ Target#Destination|Heading alias]]\n\n![[TZ Target#Destination]]\n\nMath $E=mc^2$.\n\nA footnote[^1].\n[^1]: Footnote detail.\n\n%%Hidden comment%%\n\n#core-audit\n\nBody-only needle.'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('modes, references, rename, backlinks, split, search and local graph', async () => {
  const { page } = app
  await seedNotes(app, [
    ['core-source', 'TZ Reference', fixture],
    ['core-target', 'TZ Target', '# Destination\n\nTarget content.\n\nReferenceable paragraph. ^target-block'],
    ['core-isolated', 'TZ Isolated', 'Isolated body'],
  ])
  await page.getByText('TZ Reference', { exact: true }).first().click()
  await expect(page.getByRole('toolbar', { name: 'Formatting' })).toHaveCount(0)
  const editor = page.locator('.notes-editor .cm-content').first()
  await setNoteMode(page, 'reading')
  await expect(editor).toHaveAttribute('contenteditable', 'false')
  await expect(page.locator('.notes-transclusion')).toContainText('Target content.')
  await expect(page.locator('.katex')).toHaveCount(1)
  await expect(editor).not.toContainText('Hidden comment')
  await expect(editor).not.toContainText('==highlight==')
  await expect(page.locator('.cm-footnote-ref').first()).toBeVisible()
  await setNoteMode(page, 'source')
  await expect(page.locator('.notes-transclusion')).toHaveCount(0)
  await expect(editor).toContainText('%%Hidden comment%%')
  await expect(editor).toContainText('![[TZ Target#Destination]]')
  await setNoteMode(page, 'reading')
  await page.locator('[data-wikilink-alias="Heading alias"]').click()
  const title = page.getByRole('textbox', { name: 'Note title', exact: true })
  await expect(title).toHaveValue('TZ Target')
  await expect(page.locator('.knowledge-status')).toContainText('2 backlinks')
  await title.fill('TZ Renamed')
  await title.press('Enter')
  await expect.poll(() => noteContent(app, 'core-source')).toContain('[[TZ Renamed#Destination|Heading alias]]')
  await page.getByRole('button', { name: 'Back', exact: true }).click()
  await expect(title).toHaveValue('TZ Reference')
  await expect(page.locator('[data-wikilink-alias="Heading alias"]')).toHaveText('Heading alias')
  await expect(page.locator('.notes-transclusion')).toContainText('TZ Renamed')

  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('switch', { name: 'Split right', exact: true }).click()
  await expect(page.getByRole('combobox', { name: 'Split note', exact: true })).toBeVisible()
  await expect(page.locator('.knowledge-split .notes-editor')).toBeVisible()
  await page.getByRole('button', { name: 'Close split', exact: true }).click()
  await expect(page.locator('.knowledge-split')).toHaveCount(0)

  // The explorer has no search tab; spotlight (⌥Space / ⌘K) is the search.
  await expect(page.getByRole('button', { name: 'Search notes', exact: true })).toHaveCount(0)
  await expect(page.getByRole('searchbox')).toHaveCount(0)
  await page.keyboard.press('Meta+k')
  const spotlight = page.getByRole('dialog', { name: 'Spotlight' })
  await spotlight.getByRole('textbox', { name: 'Search everything' }).fill('TZ Isolated')
  await expect(spotlight.locator('[data-index]')).toHaveCount(1)
  await expect(spotlight.locator('[data-index]')).toContainText('TZ Isolated')
  await page.keyboard.press('Escape')
  await expect(spotlight).toHaveCount(0)

  // The graph opens as a tab in the same strip as the notes (told apart by its icon);
  // the explorer stays, and the note's tab brings the note back.
  await page.getByRole('button', { name: 'Local graph', exact: true }).click()
  const tabs = page.getByRole('tablist', { name: 'Open items' })
  await expect(tabs.getByRole('tab', { name: 'Graph', exact: true })).toHaveAttribute('aria-selected', 'true')
  await expect(page.locator('.knowledge-breadcrumb')).toHaveText('Local graph')
  await expect(page.getByRole('complementary', { name: 'Note files' })).toBeVisible()
  await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
  await expect(page.locator('.knowledge-status')).toContainText(/[1-9]\d* items · [1-9]\d* links/)
  await expect(page.getByRole('navigation', { name: 'TwoZero' }).getByRole('button', { name: 'Graph', exact: true })).toHaveAttribute('aria-current', 'page')
  await tabs.getByRole('tab', { name: 'TZ Reference', exact: true }).click()
  await expect(title).toHaveValue('TZ Reference')
  await expect(tabs.getByRole('tab', { name: 'Graph', exact: true })).toHaveAttribute('aria-selected', 'false')
  expect(app.errors).toEqual([])
})
