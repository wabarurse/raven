// Port of desktop/e2e/attachments.spec.ts. v1's second test drove the mobile
// WebView bundle (mobile/src/generated/notesHtml) through Electron; that bundle
// is built from v1 and is not part of the Tauri app, so it is not ported here.
import { expect, test } from '@playwright/test'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { closeBrowser, launch, type App } from './harness'

const here = fileURLToPath(new URL('.', import.meta.url))
const fixture = (name: string) => join(here, 'fixtures', 'attachment.' + name)

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('imports cached originals immediately, navigates PDF pages, reuses and renames stable attachments, and exports snapshots offline', async () => {
  const { page } = app
  // v1 used context.setOffline(true). Playwright-WebKit's offline emulation
  // also blocks blob: URLs and setFiles() reads (harness limits, not app
  // behaviour), so "offline" here means the backend is unreachable: every
  // request to the API aborts from the start, and attachment bytes can only
  // come from the local cache.
  await page.route(app.api.url + '/**', (route) => route.abort())
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await page.locator('.cm-content').click(); await page.keyboard.type('Attachment test\n\n')
  // Real multi-file input and shared upload path, no metadata/cache fixtures injected.
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  const chooser = page.waitForEvent('filechooser')
  await page.getByRole('menuitem', { name: 'Attach files…', exact: true }).click()
  await (await chooser).setFiles([fixture('png'), fixture('pdf')])
  await expect(page.locator('.attachment-image')).toHaveAttribute('data-ready', 'true')
  await expect.poll(() => page.locator('.attachment-image img').evaluate((img: HTMLImageElement) => img.naturalWidth)).toBe(1200)
  const pdf = page.locator('.cm-file-embed .attachment-pdf')
  await expect(pdf).toHaveAttribute('data-ready', 'true')
  await expect(pdf.getByRole('spinbutton', { name: 'PDF page number' })).toHaveAttribute('max', '2')
  await pdf.getByRole('button', { name: 'Next PDF page', exact: true }).click()
  await expect(pdf.getByRole('spinbutton')).toHaveValue('2')
  await expect(pdf.locator('[data-page="2"] .textLayer')).toContainText('aurora-on-page-2')
  await pdf.getByRole('button', { name: 'Open preview', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'PDF preview', exact: true })
  await expect(dialog.locator('.attachment-pdf')).toHaveAttribute('data-ready', 'true')
  await expect(dialog.getByRole('spinbutton')).toHaveValue('2')
  await dialog.getByRole('button', { name: 'Find in PDF' }).click()
  await dialog.getByRole('searchbox', { name: 'Search PDF' }).fill('aurora-on-page-1')
  await expect(dialog.getByRole('spinbutton')).toHaveValue('1')
  await expect(dialog.locator('.attachment-search')).toContainText('1 of 1 pages')
  await dialog.getByRole('button', { name: 'Close PDF search' }).click()
  await dialog.getByRole('button', { name: 'PDF outline' }).click()
  await expect(dialog.locator('.attachment-outline button')).toHaveCount(2)
  await dialog.locator('.attachment-outline button').last().click()
  await expect(dialog.getByRole('spinbutton')).toHaveValue('2')

  // Capture what the reader copies (webview clipboard or the native bridge,
  // whichever the build routes it through) instead of reading the OS clipboard.
  await page.evaluate(() => {
    const w = window as unknown as { __copied: string[]; __TWOZERO_BRIDGE__: { copyText?: (text: string) => Promise<void> } }
    w.__copied = []
    const capture = async (text: string) => { w.__copied.push(text) }
    navigator.clipboard.writeText = capture
    w.__TWOZERO_BRIDGE__.copyText = capture
  })
  await dialog.locator('[data-page="2"] .textLayer span').filter({ hasText: 'aurora-on-page-2' }).evaluate(span => { const range = document.createRange(); range.selectNodeContents(span); const selection = window.getSelection()!; selection.removeAllRanges(); selection.addRange(range); span.dispatchEvent(new Event('pointerup', { bubbles: true })) })
  await dialog.locator('summary').click(); await dialog.getByRole('button', { name: 'Copy quote with link' }).click()
  const copied = () => page.evaluate(() => (window as unknown as { __copied: string[] }).__copied.at(-1) ?? '')
  await expect.poll(copied).toContain('#page=2')
  const quote = await copied()
  expect(quote).toContain('> Search token: aurora-on-page-2.')
  expect(quote).toContain('selection=')
  const link = quote.split('\n').at(-1)!
  await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()

  await page.getByRole('button', { name: 'Note options', exact: true }).click(); await page.getByRole('menuitem', { name: 'Reuse attachment…' }).click()
  await page.getByRole('dialog', { name: 'Reuse attachment', exact: true }).getByRole('button', { name: 'Insert attachment attachment.png', exact: true }).click()
  await expect(page.locator('.attachment-image[data-ready="true"]')).toHaveCount(2)

  // WAB-236: the sidebar catalog starts collapsed, marks each row image/pdf, and hides its actions behind "…".
  const catalog = page.locator('aside .attachment-catalog'), attachmentsHeader = catalog.getByRole('button', { name: 'Attachments', exact: true })
  await expect(attachmentsHeader).toHaveAttribute('aria-expanded', 'false')
  await expect(catalog.locator('.attachment-file-row')).toHaveCount(0)
  await attachmentsHeader.click()
  await expect(attachmentsHeader).toHaveAttribute('aria-expanded', 'true')
  await expect(catalog.locator('.attachment-file-row[data-kind="image"]')).toHaveCount(1)
  const pdfRow = catalog.locator('.attachment-file-row[data-kind="pdf"]')
  await expect(pdfRow).toHaveCount(1)
  // (v1 asserted per-kind icon classes and colours; v2 draws both kinds in the monochrome sheet.)
  const pdfActions = pdfRow.getByRole('button', { name: 'Actions for attachment.pdf', exact: true })
  await expect(pdfActions).toHaveCSS('opacity', '0')
  await pdfRow.hover()
  await expect(pdfActions).toHaveCSS('opacity', '1')
  await pdfActions.click()
  await expect(page.getByRole('menuitem', { name: 'Save original', exact: true })).toBeVisible()
  await page.getByRole('menuitem', { name: 'Rename', exact: true }).click()
  await page.getByRole('textbox', { name: 'Attachment name', exact: true }).fill('Renamed report')
  await page.getByRole('dialog', { name: 'Rename attachment', exact: true }).getByRole('button', { name: 'Save', exact: true }).click()
  await expect(page.getByRole('dialog', { name: 'Rename attachment', exact: true })).toHaveCount(0)

  // A page link copied before the rename still resolves by ID.
  await page.evaluate(text => { const el = document.querySelector('.cm-content') as any; const view = (el.cmTile ?? el.cmView).root.view; view.dispatch({ changes: { from: view.state.doc.length, insert: '\n\n' + text + '\n' }, selection: { anchor: 0 } }) }, link)
  await page.getByRole('button', { name: 'Reading view', exact: true }).click()
  await page.locator('[data-wikilink-target^="file:"]').click()
  await expect(dialog.getByRole('spinbutton')).toHaveValue('2')
  await expect.poll(() => page.evaluate(() => window.getSelection()?.toString())).toContain('aurora-on-page-2')
  await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()

  // Real export preparation; the harness records the HTML handed to the native side.
  await page.getByRole('button', { name: 'Note options', exact: true }).click(); await page.getByRole('menuitem', { name: 'Export PDF…', exact: true }).click()
  await expect.poll(() => app.native.pdfs.at(-1)?.html ?? '').toContain('Open original PDF')
  const exported = await page.evaluate(html => { const doc = new DOMParser().parseFromString(html, 'text/html'); return { images: [...doc.images].map(image => image.src), links: [...doc.querySelectorAll('[data-pdf] a')].map(a => a.textContent) } }, app.native.pdfs.at(-1)!.html)
  expect(exported.images).toHaveLength(3); expect(exported.images.every(src => src.startsWith('data:image/'))).toBe(true)
  expect(exported.links[0]).toContain('Page 2 of 2')
  await page.getByRole('button', { name: 'Open attachment Renamed report', exact: true }).click()
  await expect(dialog.locator('.attachment-pdf')).toHaveAttribute('data-ready', 'true')
  await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()
  // WebKit reports the benign "ResizeObserver loop completed" notice as a page error.
  expect(app.errors.filter((e) => !e.includes('ResizeObserver loop'))).toEqual([])
})
