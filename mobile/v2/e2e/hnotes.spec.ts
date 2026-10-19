// Handwritten notes on the phone: the Svelte chrome around the native
// PencilKit canvas (stood in for by the harness), the local-first store
// (hnotes.db + Documents/hnotes/…), the page manager and automatic sync. The
// canvas itself is exercised on the simulator by `npm run test:ios`.
import { expect, test, type Page as PwPage } from '@playwright/test'
import { existsSync } from 'node:fs'
import { closeBrowser, fixture, hnoteRows, launch, type App } from './harness'

let app: App
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

type Page = { id: string; hnote_id: string; position: number; template: string; drawing_path: string | null; preview_path: string | null; background_path: string | null; dirty: number }
/** Notebook actions are direct buttons, without an overflow sheet. */
async function notebookAction(page: PwPage, action: string) {
  await page.getByRole('button', { name: action, exact: true }).click()
}

const pages = (hnoteId: string) => hnoteRows<Page>(app, 'SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position', [hnoteId])

test('create a notebook, draw (debounced local save), tools, title, templates, images and PDF import', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await expect(page.getByText('No handwritten notes yet. Tap + to start one.')).toBeVisible()
  // No manual Sync button: handwritten notes sync on their own.
  await expect(page.getByRole('button', { name: /Sync/ })).toHaveCount(0)
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (1)')
  const [hnote] = hnoteRows<{ id: string }>(app, 'SELECT id FROM hnotes')
  // A brand-new notebook gets its first page, and the canvas mounts over the placeholder.
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  await expect.poll(async () => (await app.canvas()).props.pages?.length).toBe(1)
  const canvas = await app.canvas()
  expect(canvas.mounts).toBe(1)
  // A new notebook starts on the Pen (B6), shown as the one highlighted tool.
  await expect(page.getByRole('button', { name: 'Pen', exact: true })).toHaveAttribute('aria-pressed', 'true')
  await expect(page.getByRole('button', { name: 'Eraser', exact: true })).toHaveAttribute('aria-pressed', 'false')
  expect(canvas.props).toMatchObject({ tool: 'pen', color: '#000000', strokeWidth: 5, pageAspectRatio: 8.5 / 11, pageMargin: 16, pageGap: 24, minZoom: 0.5, maxZoom: 5 })
  // The native view sits over the host — measured where the host settles, not
  // where the push animation had it a moment earlier.
  await expect.poll(async () => (await page.getByTestId('hnote-canvas').boundingBox())!.x).toBe(0)
  const box = (await page.getByTestId('hnote-canvas').boundingBox())!
  await expect.poll(async () => (await app.canvas()).props.rect).toEqual({ x: box.x, y: box.y, width: box.width, height: box.height })
  const [first] = pages(hnote.id)

  // Tools, colours and widths reach the native view; an eraser lift asks for the pen back.
  await page.getByRole('button', { name: 'Eraser', exact: true }).click()
  await page.getByRole('button', { name: 'Red', exact: true }).click()
  // Stroke width is one stepper now, not three unlabelled dots: Medium → Thick.
  await page.getByRole('button', { name: /^Stroke width/ }).click()
  await expect.poll(async () => (await app.canvas()).props).toMatchObject({ tool: 'eraser', color: '#E11D2E', strokeWidth: 10 })
  await app.canvasEmit('requestPenTool', {})
  await expect(page.getByRole('button', { name: 'Pen', exact: true })).toHaveAttribute('aria-pressed', 'true')
  await app.canvasEmit('historyChanged', { pageId: first.id, canUndo: true, canRedo: false })
  await page.getByRole('button', { name: 'Undo', exact: true }).click()
  await expect.poll(async () => (await app.canvas()).calls.filter(([name]) => name === 'undo')).toEqual([['undo', { pageId: first.id }]])

  // A stroke: saved locally after the debounce — drawing + preview moved into the store, cover updated.
  await app.canvasEmit('drawingChanged', { pageId: first.id })
  await expect(page.locator('.mobile-save-state')).toHaveText(/Saving…|Saved/)
  await expect.poll(() => pages(hnote.id)[0].drawing_path).toBe(`hnotes/${hnote.id}/pages/${first.id}/drawing`)
  expect(existsSync(app.native.blob(`hnotes/${hnote.id}/pages/${first.id}/drawing`))).toBe(true)
  expect(existsSync(app.native.blob(`hnotes/${hnote.id}/pages/${first.id}/preview.png`))).toBe(true)
  expect(hnoteRows(app, 'SELECT preview_path FROM hnotes')).toEqual([{ preview_path: `hnotes/${hnote.id}/pages/${first.id}/preview.png` }])
  await expect.poll(async () => (await app.canvas()).props.pages[0].drawingUrl).toContain(`/pages/${first.id}/drawing?v=`)

  // Rename: the canvas steps aside while the title is edited.
  await page.getByTestId('hnote-title').click()
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await page.getByRole('textbox', { name: 'Notebook title' }).fill('Sketchbook')
  await page.getByRole('textbox', { name: 'Notebook title' }).press('Enter')
  await expect(page.getByTestId('hnote-title')).toHaveText('Sketchbook')
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  expect(hnoteRows(app, 'SELECT title FROM hnotes')).toEqual([{ title: 'Sketchbook' }])

  // + Page chooses the new page's template, preserving existing pages.
  await notebookAction(page, 'Add page')
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await page.getByRole('dialog', { name: 'Add Page', exact: true }).getByRole('button', { name: 'Grid' }).click()
  await expect.poll(() => pages(hnote.id).map((p) => p.template)).toEqual(['blank', 'grid'])
  await expect.poll(async () => (await app.canvas()).calls.filter(([name]) => name === 'scrollToPage').at(-1)).toEqual(['scrollToPage', { index: 1, animated: true }])
  // Pull past the last page inherits that template; the header counter follows.
  await app.canvasEmit('requestCreatePage', {})
  await expect.poll(() => pages(hnote.id).map((p) => p.template)).toEqual(['blank', 'grid', 'grid'])
  await app.canvasEmit('activePageChange', { pageId: pages(hnote.id)[2].id, index: 2 })
  await expect(page.getByRole('button', { name: 'Pages', exact: true })).toHaveAttribute('title', 'Page 3 of 3')

  // Add Image → an image layer on the current page, centred, 40% wide.
  const imageChooser = page.waitForEvent('filechooser')
  await notebookAction(page, 'Add image')
  await (await imageChooser).setFiles(fixture('attachment.png'))
  await expect.poll(() => hnoteRows(app, 'SELECT hnote_page_id, x, width FROM hnote_page_images')).toEqual([{ hnote_page_id: pages(hnote.id)[2].id, x: 0.3, width: 0.4 }])
  await expect.poll(async () => (await app.canvas()).props.pages[2].images.length).toBe(1)
  const [image] = hnoteRows<{ id: string }>(app, 'SELECT id FROM hnote_page_images')
  await app.canvasEmit('imageTransformChanged', { pageId: pages(hnote.id)[2].id, imageId: image.id, x: 0.1, y: 0.2, width: 0.5, height: 0.25, rotation: 0.5 })
  await expect.poll(() => hnoteRows(app, 'SELECT x, y, width, height, rotation FROM hnote_page_images')).toEqual([{ x: 0.1, y: 0.2, width: 0.5, height: 0.25, rotation: 0.5 }])
  await app.canvasEmit('imageDeleteRequested', { pageId: pages(hnote.id)[2].id, imageId: image.id })
  await expect.poll(() => hnoteRows(app, 'SELECT id FROM hnote_page_images').length).toBe(0)

  // Import PDF → rasterized on-device, one page per PDF page with the page as its backdrop.
  const pdfChooser = page.waitForEvent('filechooser')
  await notebookAction(page, 'Import PDF')
  await (await pdfChooser).setFiles(fixture('attachment.pdf'))
  await expect.poll(() => pages(hnote.id).length).toBe(5)
  expect(pages(hnote.id).slice(3).map((p) => p.background_path)).toEqual(pages(hnote.id).slice(3).map((p) => `hnotes/${hnote.id}/pages/${p.id}/background.png`))

  // A two-finger long-press on a page asks before deleting it.
  const doomed = pages(hnote.id)[4].id
  await app.canvasEmit('pageLongPress', { pageId: doomed })
  await page.getByRole('dialog', { name: 'Delete Page' }).getByRole('button', { name: 'Delete' }).click()
  await expect.poll(() => pages(hnote.id).length).toBe(4)
  expect(hnoteRows(app, "SELECT entity FROM tombstones WHERE id = ?", [doomed])).toEqual([{ entity: 'page' }])

  // Export PDF → the page previews composed natively, then the share sheet.
  await notebookAction(page, 'Export PDF')
  await expect.poll(() => app.native.shared).toEqual([{ name: `Sketchbook_${hnote.id}.pdf`, mime: 'application/pdf', size: expect.any(Number) }])

  // Leaving flushes and takes the native view down.
  await page.getByRole('button', { name: 'Back to handwritten notes' }).click()
  await expect.poll(async () => (await app.canvas()).unmounts).toBe(1)
  await expect(page.getByRole('button', { name: 'Sketchbook', exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('cancelling export restores controls while old export files clean up independently', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  const exportButton = page.getByRole('button', { name: 'Export PDF', exact: true })
  await expect(exportButton).toBeEnabled()

  const call = app.native.call.bind(app.native)
  const shared: string[] = []
  const pending: { url: string; release: () => void }[] = []
  app.native.call = async (op, args) => {
    if (op === 'share') {
      await call(op, args)
      shared.push(args.url)
      return { ok: false, canceled: true }
    }
    if (op === 'fileRemove' && (args.url.endsWith('.pdf') || args.url.includes('/hnote-export-'))) {
      await new Promise<void>((release) => pending.push({ url: args.url, release }))
    }
    return call(op, args)
  }
  try {
    await exportButton.click()
    await expect.poll(() => pending.length).toBe(1)
    // No disk-operation timeout should keep the editor in its exporting state.
    await expect(exportButton).toBeEnabled({ timeout: 500 })
    await page.getByRole('button', { name: 'Eraser', exact: true }).click()
    await expect.poll(async () => (await app.canvas()).props.tool).toBe('eraser')
    await expect(page.getByRole('alert')).toHaveCount(0)

    await exportButton.click()
    await expect.poll(() => pending.length).toBe(2)
    await expect(exportButton).toBeEnabled({ timeout: 500 })
    expect(shared).toHaveLength(2)
    expect(shared[0]).not.toBe(shared[1])
    expect(existsSync(app.native.path(shared[0]))).toBe(true)
    expect(existsSync(app.native.path(shared[1]))).toBe(true)
    pending[0].release()
    await expect.poll(() => existsSync(app.native.path(shared[0]))).toBe(false)
    expect(existsSync(app.native.path(shared[1]))).toBe(true)
    pending[1].release()
    await expect.poll(() => existsSync(app.native.path(shared[1]))).toBe(false)
    expect(app.errors).toEqual([])
  } finally {
    for (const cleanup of pending) cleanup.release()
  }
})

test('page manager: jump, add, select (tap and drag), duplicate, move to another notebook, delete', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (1)')
  await page.getByRole('button', { name: 'Back to handwritten notes' }).click()
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (2)')
  const [target, source] = hnoteRows<{ id: string; title: string }>(app, 'SELECT id, title FROM hnotes ORDER BY title')
  await expect.poll(() => pages(source.id).length).toBe(1)

  await notebookAction(page, 'Pages')
  const manager = page.getByRole('dialog', { name: 'Pages' })
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await manager.getByRole('button', { name: '+ Add' }).click()
  await page.getByRole('dialog', { name: 'New Page Template' }).getByRole('button', { name: 'Lined' }).click()
  await manager.getByRole('button', { name: '+ Add' }).click()
  await page.getByRole('dialog', { name: 'New Page Template' }).getByRole('button', { name: 'Same as Current' }).click()
  await expect(manager.getByRole('button', { name: /^Page \d$/ })).toHaveCount(3)
  expect(pages(source.id).map((p) => p.template)).toEqual(['blank', 'lined', 'blank'])

  // Drag sideways across the first two thumbnails in Select mode, then tap the third.
  await manager.getByRole('button', { name: 'Select' }).click()
  const [a, b] = [await manager.getByRole('button', { name: 'Page 1' }).boundingBox(), await manager.getByRole('button', { name: 'Page 2' }).boundingBox()]
  await page.evaluate(({ from, to }) => {
    // Desktop WebKit can't construct Touch objects; the handlers only read clientX/clientY.
    const grid = document.querySelector('.mobile-page-grid')!
    const fire = (type: string, x: number, y: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: x, clientY: y }] })
      Object.defineProperty(event, 'changedTouches', { value: [{ clientX: x, clientY: y }] })
      grid.dispatchEvent(event)
    }
    fire('touchstart', from.x, from.y)
    for (let i = 1; i <= 6; i++) fire('touchmove', from.x + ((to.x - from.x) * i) / 6, from.y)
    fire('touchend', to.x, to.y)
  }, { from: { x: a!.x + a!.width / 2, y: a!.y + a!.height / 2 }, to: { x: b!.x + b!.width / 2, y: b!.y + b!.height / 2 } })
  await expect(manager.getByText('2 selected')).toBeVisible()
  await manager.getByRole('button', { name: 'Page 3' }).click()
  await expect(manager.getByText('3 selected')).toBeVisible()
  await manager.getByRole('button', { name: 'Page 3' }).click()
  await manager.getByRole('button', { name: 'Duplicate' }).click()
  await expect(manager.getByRole('button', { name: /^Page \d$/ })).toHaveCount(5)
  expect(pages(source.id).map((p) => p.template)).toEqual(['blank', 'blank', 'lined', 'lined', 'blank'])

  await manager.getByRole('button', { name: 'Select' }).click()
  await manager.getByRole('button', { name: 'Page 5' }).click()
  await manager.getByRole('button', { name: 'Move to…' }).click()
  await page.getByRole('dialog', { name: 'Move pages to' }).getByRole('button', { name: target.title }).click()
  await expect.poll(() => [pages(source.id).length, pages(target.id).length]).toEqual([4, 2])

  await manager.getByRole('button', { name: 'Select' }).click()
  await manager.getByRole('button', { name: 'Page 4' }).click()
  await manager.getByRole('button', { name: 'Delete', exact: true }).click()
  await page.getByRole('dialog', { name: 'Delete Pages' }).getByRole('button', { name: 'Delete' }).click()
  await expect.poll(() => pages(source.id).length).toBe(3)

  // Tap a thumbnail (not selecting) → jump there and close.
  await manager.getByRole('button', { name: 'Page 2' }).click()
  await expect(manager).toHaveCount(0)
  await expect.poll(async () => (await app.canvas()).calls.filter(([name]) => name === 'scrollToPage').at(-1)).toEqual(['scrollToPage', { index: 1, animated: true }])
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  expect(app.errors).toEqual([])
})

test('handwritten notes sync on their own (blobs, then the manifest), delete by long-press, and a first launch hydrates', async () => {
  const snapshot = {
    serverTime: '2026-09-19T00:00:00Z',
    hnotes: [{ id: 'server-hnote', title: 'From the iPad', isPinned: false, createdAt: '2026-01-01T00:00:00Z', updatedAt: '2026-01-01T00:00:00Z', pages: [] }],
  }
  app = await launch({ api: ({ url }) => (url.startsWith('/api/hnotes/sync/snapshot') ? snapshot : url.startsWith('/api/hnotes/sync/push') ? { serverTime: '2026-09-19T12:00:00Z' } : undefined) })
  const { page } = app
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await expect(page.getByRole('button', { name: 'From the iPad', exact: true })).toBeVisible()
  expect(hnoteRows(app, "SELECT dirty FROM hnotes WHERE id = 'server-hnote'")).toEqual([{ dirty: 0 }])
  // The footer now says when, too ("Synced · 1d ago" for a day-old push).
  await expect(page.locator('.knowledge-vault [role=status]')).toHaveText(/^Synced/)

  await page.getByRole('button', { name: '+ New', exact: true }).click()
  const [hnote] = hnoteRows<{ id: string }>(app, "SELECT id FROM hnotes WHERE id != 'server-hnote'")
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  await app.canvasEmit('drawingChanged', { pageId: pages(hnote.id)[0].id })
  await expect.poll(() => pages(hnote.id)[0].drawing_path).not.toBeNull()
  await page.getByRole('button', { name: 'Back to handwritten notes' }).click()
  // A quiet period after the last write, then the push runs by itself.
  await expect.poll(() => app.api.calls.some((c) => c.url === '/api/hnotes/sync/push'), { timeout: 15_000 }).toBe(true)
  const calls = app.api.calls.filter((c) => c.url.includes('/blobs/') || c.url.includes('/sync/push') && c.url.includes('hnotes'))
  expect(calls.map((c) => `${c.method} ${c.url.replace(/[0-9a-f-]{36}/g, 'ID')}`)).toEqual([
    'PUT /api/hnotes/ID/pages/ID/blobs/drawing',
    'PUT /api/hnotes/ID/pages/ID/blobs/preview',
    'POST /api/hnotes/sync/push',
  ])
  expect(JSON.parse(calls.at(-1)!.body).hnotes.map((h: { id: string }) => h.id).sort()).toEqual([hnote.id, 'server-hnote'].sort())
  // The footer now says when, too ("Synced · 1d ago" for a day-old push).
  await expect(page.locator('.knowledge-vault [role=status]')).toHaveText(/^Synced/)

  // Long-press a row → Delete → confirm.
  await page.locator('.knowledge-file-row:has-text("From the iPad")').evaluate(async (row) => {
    const fire = (type: string) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: 50, clientY: 50 }] })
      row.dispatchEvent(event)
    }
    fire('touchstart')
    await new Promise((r) => setTimeout(r, 650))
    fire('touchend')
  })
  await page.getByRole('menuitem', { name: 'Delete', exact: true }).click()
  await page.getByRole('dialog', { name: 'Delete Notebook' }).getByRole('button', { name: 'Delete' }).click()
  await expect(page.getByRole('button', { name: 'From the iPad', exact: true })).toHaveCount(0)
  expect(hnoteRows(app, "SELECT entity FROM tombstones WHERE id = 'server-hnote'")).toEqual([{ entity: 'hnote' }])
  expect(app.errors).toEqual([])
})


test('shared library keeps notebook bookmarks/search separate, and media undo persists', async () => {
  app = await launch()
  const p = app.page
  await p.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await p.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(p.getByTestId('hnote-title')).toBeVisible()
  const [hnote] = hnoteRows<{ id: string }>(app, 'SELECT id FROM hnotes')
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  const [first] = pages(hnote.id)
  await expect(p.getByRole('button', { name: 'Undo', exact: true })).toBeDisabled()
  const chooser = p.waitForEvent('filechooser')
  await notebookAction(p, 'Add image')
  await (await chooser).setFiles(fixture('attachment.png'))
  await expect.poll(async () => (await app.canvas()).props.pages[0].images.length).toBe(1)
  const image = (await app.canvas()).props.pages[0].images[0]
  await app.canvasEmit('imageDeleteRequested', { pageId: first.id, imageId: image.id })
  await expect.poll(() => hnoteRows(app, 'SELECT id FROM hnote_page_images').length).toBe(0)
  await app.canvasEmit('imagesRestored', { pageId: first.id, images: [image] })
  await expect.poll(() => hnoteRows(app, 'SELECT id FROM hnote_page_images')).toEqual([{ id: image.id }])
  await app.canvasEmit('drawingChanged', { pageId: first.id })
  // Export immediately: it must await the queued save and use refreshed URLs.
  await notebookAction(p, 'Export PDF')
  await expect.poll(() => app.native.shared.length).toBe(1)
  expect(pages(hnote.id)[0].preview_path).not.toBeNull()
  await p.getByRole('button', { name: 'Back to handwritten notes' }).click()
  const list = p.getByRole('complementary', { name: 'Handwritten notes' })
  await list.locator('.knowledge-file-row').evaluate(async (row) => {
    const event = new Event('touchstart', { bubbles: true })
    Object.defineProperty(event, 'touches', { value: [{ clientX: 50, clientY: 50 }] })
    row.dispatchEvent(event)
    await new Promise((resolve) => setTimeout(resolve, 650))
    row.dispatchEvent(new Event('touchend', { bubbles: true }))
  })
  await p.getByRole('menuitem', { name: 'Bookmark', exact: true }).click()
  await list.getByRole('button', { name: 'Bookmarks', exact: true }).click()
  await expect(list.locator('.knowledge-file-row')).toHaveCount(1)
  await list.getByRole('button', { name: 'Search handwritten notes', exact: true }).click()
  await list.getByRole('searchbox').fill('does not exist')
  await expect(list.locator('.knowledge-file-row')).toHaveCount(0)
  await list.getByRole('searchbox').fill('new hnote')
  await expect(list.locator('.knowledge-file-row')).toHaveCount(1)
  await p.screenshot({ path: 'test-results/hnotes-mobile.png' })
  expect(app.errors).toEqual([])
})


test('iPad layout keeps tools reachable and the native canvas aligned after rotation', async () => {
  app = await launch()
  const p = app.page
  await p.setViewportSize({ width: 834, height: 1194 })
  await p.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await p.getByRole('button', { name: '+ New', exact: true }).click()
  await expect(p.getByTestId('hnote-title')).toBeVisible()
  for (const viewport of [{ width: 834, height: 1194 }, { width: 1194, height: 834 }]) {
    await p.setViewportSize(viewport)
    for (const tool of ['Pen', 'Eraser', 'Lasso', 'Undo', 'Redo', 'Add image', 'Import PDF', 'Export PDF', 'Add page', 'Pages']) {
      const button = p.getByRole('button', { name: tool, exact: true })
      await expect(button).toBeInViewport({ ratio: 1 })
      const rect = (await button.boundingBox())!
      expect(rect.x).toBeGreaterThanOrEqual(0)
      expect(rect.x + rect.width).toBeLessThanOrEqual(viewport.width)
    }
    await expect.poll(async () => {
      const box = (await p.getByTestId('hnote-canvas').boundingBox())!
      const actual = (await app.canvas()).props.rect
      return Math.abs(box.x - actual.x) + Math.abs(box.y - actual.y) + Math.abs(box.width - actual.width) + Math.abs(box.height - actual.height)
    }).toBeLessThan(1)
    expect(await p.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(viewport.width)
    await p.screenshot({ path: `test-results/hnotes-ipad-${viewport.width}.png` })
  }
  await expect(p.getByRole('button', { name: 'More notebook actions' })).toHaveCount(0)
  const header = p.locator('.mobile-hnote > header')
  await expect(header.getByRole('button', { name: 'Add page', exact: true })).toBeVisible()
  await expect(header.getByRole('button', { name: 'Pages', exact: true })).toBeVisible()
  const tools = p.locator('.mobile-hnote-row')
  for (const action of ['Add image', 'Import PDF', 'Export PDF']) await expect(tools.getByRole('button', { name: action, exact: true })).toBeVisible()
  await notebookAction(p, 'Pages')
  await expect(p.getByRole('dialog', { name: 'Pages', exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})
