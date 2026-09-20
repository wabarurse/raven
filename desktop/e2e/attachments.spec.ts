import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startStubApi, stopStubApi } from './stubApi'

const fixture = (name: string) => join(__dirname, 'fixtures', 'attachment.' + name)

test('imports cached originals immediately, navigates PDF pages, reuses and renames stable attachments, and exports snapshots offline', async () => {
  const data = mkdtempSync(join(tmpdir(), 'twozero-attachments-')), api = await startStubApi(0)
  const address = api!.address() as { port: number }
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, TWOZERO_USER_DATA_DIR: data, TWOZERO_TEST_API_URL: `http://localhost:${address.port}`, ELECTRON_RENDERER_URL: '' } })
  const errors: string[] = []
  try {
    const page = await app.firstWindow()
    page.on('pageerror', error => errors.push(error.message))
    await page.context().setOffline(true)
    await page.getByRole('button', { name: '+ New', exact: true }).click()
    await page.locator('.cm-content').click(); await page.keyboard.type('Attachment test\n\n')
    // Real multi-file input and shared upload hook, no metadata/cache fixtures injected.
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    const chooser = page.waitForEvent('filechooser')
    await page.getByRole('menuitem', { name: 'Attach files…', exact: true }).click()
    await (await chooser).setFiles([fixture('png'), fixture('pdf')])
    await expect(page.locator('.attachment-image')).toHaveAttribute('data-ready', 'true')
    await expect.poll(() => page.locator('.attachment-image img').evaluate((img: HTMLImageElement) => img.naturalWidth)).toBe(1200)
    const pdf = page.locator('.cm-file-embed .attachment-pdf')
    await expect(pdf).toHaveAttribute('data-ready', 'true')
    await expect(pdf.getByRole('spinbutton', { name: 'PDF page number' })).toHaveAttribute('max', '2')
    await page.context().setOffline(true)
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
    const clipboard = await app.evaluate(({ clipboard }) => ({ text: clipboard.readText(), html: clipboard.readHTML(), rtf: clipboard.readRTF(), image: clipboard.readImage().toDataURL() }))
    let link = ''
    try {
      await app.evaluate(({ clipboard }) => clipboard.writeText('attachment-copy-pending'))
      await dialog.locator('[data-page="2"] .textLayer span').filter({ hasText: 'aurora-on-page-2' }).evaluate(span => { const range = document.createRange(); range.selectNodeContents(span); const selection = window.getSelection()!; selection.removeAllRanges(); selection.addRange(range); span.dispatchEvent(new Event('pointerup', { bubbles: true })) })
      await dialog.locator('summary').click(); await dialog.getByRole('button', { name: 'Copy quote with link' }).click()
      await expect.poll(() => app.evaluate(({ clipboard }) => clipboard.readText())).toContain('#page=2')
      const quote = await app.evaluate(({ clipboard }) => clipboard.readText())
      expect(quote).toContain('> Search token: aurora-on-page-2.')
      expect(quote).toContain('selection=')
      link = quote.split('\n').at(-1)!
    } finally { await app.evaluate(({ clipboard, nativeImage }, saved) => clipboard.write({ ...saved, image: nativeImage.createFromDataURL(saved.image) }), clipboard) }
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
    await expect(catalog.locator('.attachment-file-row[data-kind="image"] svg.attachment-icon-image')).toHaveCount(1)
    const pdfRow = catalog.locator('.attachment-file-row[data-kind="pdf"]')
    await expect(pdfRow.locator('svg.attachment-icon-pdf')).toHaveCount(1)
    const pdfActions = pdfRow.getByRole('button', { name: 'Actions for attachment.pdf', exact: true })
    await expect(pdfActions).toHaveCSS('opacity', '0')
    await pdfRow.hover()
    await expect(pdfActions).toHaveCSS('opacity', '1')
    await pdfActions.click()
    await expect(page.getByRole('menuitem', { name: 'Save original', exact: true })).toBeVisible()
    await page.screenshot({ path: test.info().outputPath('attachment-catalog.png'), clip: { x: 0, y: 0, width: 420, height: 700 } })
    await page.getByRole('menuitem', { name: 'Rename', exact: true }).click()
    await page.getByRole('textbox', { name: 'Attachment name', exact: true }).fill('Renamed report')
    await page.getByRole('dialog', { name: 'Rename attachment', exact: true }).getByRole('button', { name: 'Save', exact: true }).click()
    // A page link copied before the rename still resolves by ID.
    await page.evaluate(text => { const el = document.querySelector('.cm-content') as any; const view = (el.cmTile ?? el.cmView).root.view; view.dispatch({ changes: { from: view.state.doc.length, insert: '\n\n' + text + '\n' }, selection: { anchor: 0 } }) }, link)
    await page.getByRole('button', { name: 'Reading view', exact: true }).click()
    await page.locator('[data-wikilink-target^="file:"]').click()
    await expect(dialog.getByRole('spinbutton')).toHaveValue('2')
    await expect.poll(() => page.evaluate(() => window.getSelection()?.toString())).toContain('aurora-on-page-2')
    await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()
    // Intercept only the OS save prompt; exercise the real export preparation.
    const exportState = await app.evaluateHandle(({ ipcMain }) => { const state = { html: '' }; ipcMain.removeHandler('pdf:exportNote'); ipcMain.handle('pdf:exportNote', (_event, html: string) => { state.html = html; return { ok: true } }); return state })
    await page.getByRole('button', { name: 'Note options', exact: true }).click(); await page.getByRole('menuitem', { name: 'Export PDF', exact: true }).click()
    await expect.poll(() => app.evaluate((_, state) => state.html, exportState)).toContain('Open original PDF')
    const exported = await page.evaluate(html => { const doc = new DOMParser().parseFromString(html, 'text/html'); return { images: [...doc.images].map(image => image.src), links: [...doc.querySelectorAll('[data-pdf] a')].map(a => a.textContent) } }, await app.evaluate((_, state) => state.html, exportState))
    await exportState.dispose()
    expect(exported.images).toHaveLength(3); expect(exported.images.every(src => src.startsWith('data:image/'))).toBe(true)
    expect(exported.links[0]).toContain('Page 2 of 2')
    await page.getByRole('button', { name: 'Open attachment Renamed report', exact: true }).click()
    await expect(dialog.locator('.attachment-pdf')).toHaveAttribute('data-ready', 'true')
    await page.screenshot({ path: test.info().outputPath('desktop-pdf.png') })
    await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()
    expect(errors).toEqual([])
  } finally { await app.close(); await stopStubApi(api); rmSync(data, { recursive: true, force: true }) }
})
