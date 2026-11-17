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

/** "+ new" → the create sheet (its one choice is the infinite toggle) → create. */
async function newNotebook(page: PwPage, options: { infinite?: boolean } = {}) {
  await page.getByRole('button', { name: '+ new', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'new handwritten note' })
  const toggle = sheet.getByRole('switch', { name: /infinite note/ })
  await expect(toggle).toHaveAttribute('aria-checked', 'false')
  if (options.infinite) {
    await toggle.click()
    await expect(toggle).toHaveAttribute('aria-checked', 'true')
  }
  await sheet.getByRole('button', { name: options.infinite ? 'create infinite note' : 'create notebook' }).click()
  await expect(sheet).toHaveCount(0)
}

test('create a notebook, draw (debounced local save), tools, title, templates, images and PDF import', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await expect(page.getByText('no handwritten notes yet. tap + to start one.')).toBeVisible()
  // No manual Sync button: handwritten notes sync on their own.
  await expect(page.getByRole('button', { name: 'sync', exact: true })).toHaveCount(0)
  await newNotebook(page)
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (1)')
  const [hnote] = hnoteRows<{ id: string; layout: string }>(app, 'SELECT id, layout FROM hnotes')
  expect(hnote.layout).toBe('pages')
  // A brand-new notebook gets its first page, and the canvas mounts over the placeholder.
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  await expect.poll(async () => (await app.canvas()).props.pages?.length).toBe(1)
  const canvas = await app.canvas()
  expect(canvas.mounts).toBe(1)
  // A new notebook starts on the Pen (B6), shown as the one highlighted tool.
  await expect(page.getByRole('button', { name: 'pen', exact: true })).toHaveAttribute('aria-pressed', 'true')
  await expect(page.getByRole('button', { name: 'eraser', exact: true })).toHaveAttribute('aria-pressed', 'false')
  expect(canvas.props).toMatchObject({ tool: 'pen', color: '#000000', strokeWidth: 5, layout: 'pages', pageAspectRatio: 8.5 / 11, pageMargin: 16, pageGap: 24, minZoom: 0.5, maxZoom: 5 })
  // The native view sits over the host — measured where the host settles, not
  // where the push animation had it a moment earlier.
  await expect.poll(async () => (await page.getByTestId('hnote-canvas').boundingBox())!.x).toBe(0)
  const box = (await page.getByTestId('hnote-canvas').boundingBox())!
  await expect.poll(async () => (await app.canvas()).props.rect).toEqual({ x: box.x, y: box.y, width: box.width, height: box.height })
  const [first] = pages(hnote.id)

  // Tools, colours and widths reach the native view; an eraser lift asks for the pen back.
  await page.getByRole('button', { name: 'eraser', exact: true }).click()
  await page.getByRole('button', { name: 'red', exact: true }).click()
  // Stroke width is one stepper now, not three unlabelled dots: Medium → Thick.
  await page.getByRole('button', { name: /^stroke width/ }).click()
  await expect.poll(async () => (await app.canvas()).props).toMatchObject({ tool: 'eraser', color: '#E11D2E', strokeWidth: 10 })
  await app.canvasEmit('requestPenTool', {})
  await expect(page.getByRole('button', { name: 'pen', exact: true })).toHaveAttribute('aria-pressed', 'true')
  await app.canvasEmit('historyChanged', { pageId: first.id, canUndo: true, canRedo: false })
  await page.getByRole('button', { name: 'undo', exact: true }).click()
  await expect.poll(async () => (await app.canvas()).calls.filter(([name]) => name === 'undo')).toEqual([['undo', { pageId: first.id }]])

  // A stroke: saved locally after the debounce — drawing + preview moved into the store, cover updated.
  await app.canvasEmit('drawingChanged', { pageId: first.id })
  await expect(page.locator('.mobile-save-state')).toHaveText(/saving…|saved/)
  await expect.poll(() => pages(hnote.id)[0].drawing_path).toBe(`hnotes/${hnote.id}/pages/${first.id}/drawing`)
  expect(existsSync(app.native.blob(`hnotes/${hnote.id}/pages/${first.id}/drawing`))).toBe(true)
  expect(existsSync(app.native.blob(`hnotes/${hnote.id}/pages/${first.id}/preview.png`))).toBe(true)
  expect(hnoteRows(app, 'SELECT preview_path FROM hnotes')).toEqual([{ preview_path: `hnotes/${hnote.id}/pages/${first.id}/preview.png` }])
  await expect.poll(async () => (await app.canvas()).props.pages[0].drawingUrl).toContain(`/pages/${first.id}/drawing?v=`)

  // Rename: the canvas steps aside while the title is edited.
  await page.getByTestId('hnote-title').click()
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await page.getByRole('textbox', { name: 'notebook title' }).fill('Sketchbook')
  await page.getByRole('textbox', { name: 'notebook title' }).press('Enter')
  await expect(page.getByTestId('hnote-title')).toHaveText('Sketchbook')
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  expect(hnoteRows(app, 'SELECT title FROM hnotes')).toEqual([{ title: 'Sketchbook' }])

  // + Page chooses the new page's template, preserving existing pages. The
  // picker offers (blank, grid) × (light, dark) — lined is legacy and hidden.
  await notebookAction(page, 'add page')
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  const picker = page.getByRole('dialog', { name: 'add page', exact: true })
  await expect(picker.getByRole('button').filter({ hasNotText: /^done$/i })).toHaveText(['blank light', 'grid light', 'blank dark', 'grid dark'])
  await picker.getByRole('button', { name: 'grid dark' }).click()
  await expect.poll(() => pages(hnote.id).map((p) => p.template)).toEqual(['blank', 'grid-dark'])
  await expect.poll(async () => (await app.canvas()).props.pages[1].template).toBe('grid-dark')
  await expect.poll(async () => (await app.canvas()).calls.filter(([name]) => name === 'scrollToPage').at(-1)).toEqual(['scrollToPage', { index: 1, animated: true }])
  // Pull past the last page inherits that template; the header counter follows.
  await app.canvasEmit('requestCreatePage', {})
  await expect.poll(() => pages(hnote.id).map((p) => p.template)).toEqual(['blank', 'grid-dark', 'grid-dark'])
  await app.canvasEmit('activePageChange', { pageId: pages(hnote.id)[2].id, index: 2 })
  await expect(page.getByRole('button', { name: 'pages', exact: true })).toHaveAttribute('title', 'page 3 of 3')

  // Add Image → an image layer on the current page, centred, 40% wide.
  const imageChooser = page.waitForEvent('filechooser')
  await notebookAction(page, 'add image')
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
  await notebookAction(page, 'import pdf')
  await (await pdfChooser).setFiles(fixture('attachment.pdf'))
  await expect.poll(() => pages(hnote.id).length).toBe(5)
  expect(pages(hnote.id).slice(3).map((p) => p.background_path)).toEqual(pages(hnote.id).slice(3).map((p) => `hnotes/${hnote.id}/pages/${p.id}/background.png`))

  // A two-finger long-press on a page asks before deleting it.
  const doomed = pages(hnote.id)[4].id
  await app.canvasEmit('pageLongPress', { pageId: doomed })
  await page.getByRole('dialog', { name: 'delete page' }).getByRole('button', { name: 'delete' }).click()
  await expect.poll(() => pages(hnote.id).length).toBe(4)
  expect(hnoteRows(app, "SELECT entity FROM tombstones WHERE id = ?", [doomed])).toEqual([{ entity: 'page' }])

  // Export PDF → the page previews composed natively, then the share sheet.
  await notebookAction(page, 'export pdf')
  await expect.poll(() => app.native.shared).toEqual([{ name: `Sketchbook_${hnote.id}.pdf`, mime: 'application/pdf', size: expect.any(Number) }])

  // Leaving flushes and takes the native view down.
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await expect.poll(async () => (await app.canvas()).unmounts).toBe(1)
  await expect(page.getByRole('button', { name: 'Sketchbook', exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('load gate: "loading…" and no canvas until the native view reports the page ready; a failed blob read shows the page once nothing is syncing', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await app.canvasHoldReady()
  await newNotebook(page)
  const [hnote] = hnoteRows<{ id: string }>(app, 'SELECT id FROM hnotes')
  await expect.poll(async () => (await app.canvas()).props.pages?.length).toBe(1)
  // The native view is mounted hidden and stays hidden; the host shows the placeholder in the note area's colour.
  const loading = page.getByTestId('hnote-loading')
  await expect(loading).toHaveText('loading…')
  await expect(loading).toHaveCSS('background-color', 'rgb(23, 23, 23)')
  // No spinner anywhere on the notebook screen (the tab underneath keeps its static sync pill).
  await expect(page.locator('.mobile-hnote .mobile-spinner')).toHaveCount(0)
  let canvas = await app.canvas()
  expect(canvas.calls.find(([name]) => name === 'mount')?.[1]).toMatchObject({ hidden: true })
  expect(canvas.calls.filter(([name, args]) => name === 'update' && (args as { hidden?: boolean }).hidden === false)).toEqual([])
  expect(canvas.props.hidden).toBe(true)
  const [first] = pages(hnote.id)
  // Still loading → still gated.
  await app.canvasEmit('readyChanged', { pageId: first.id, state: 'loading', ready: false, elapsedMs: 10 })
  await page.waitForTimeout(50)
  expect((await app.canvas()).props.hidden).toBe(true)
  await expect(loading).toBeVisible()
  // Ready → the placeholder goes and the view is shown, in that order of the same update.
  await app.canvasEmit('readyChanged', { pageId: first.id, state: 'ready', ready: true, elapsedMs: 42 })
  await expect(loading).toHaveCount(0)
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  expect(app.logs.some((line) => line.includes(`page ${first.id} ready 42 ms after open`))).toBe(true)
  // Latched: a later load report (an image being added) never re-gates an open notebook.
  await app.canvasEmit('readyChanged', { pageId: first.id, state: 'loading', ready: false, elapsedMs: 900 })
  await page.waitForTimeout(50)
  expect((await app.canvas()).props.hidden).toBe(false)
  await expect(loading).toHaveCount(0)
  // A stroke, so this page has a saved preview before it is reopened.
  await app.canvasEmit('drawingChanged', { pageId: first.id })
  await expect.poll(() => pages(hnote.id)[0].preview_path).not.toBeNull()
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await expect.poll(async () => (await app.canvas()).unmounts).toBe(1)

  // Reopened with a preview on file: the saved still (the stand-in for the
  // canvas behind a web sheet) must NOT cover the placeholder — a contain-fit
  // preview swapping to the live page at a different framing is the pop the
  // gate exists to remove. The placeholder is the topmost thing in the note area.
  await page.getByRole('button', { name: 'new hnote (1)', exact: true }).click()
  await expect.poll(async () => (await app.canvas()).mounts).toBe(2)
  await expect(loading).toHaveText('loading…')
  await expect.poll(async () => (await app.canvas()).props.pages?.[0]?.id).toBe(first.id)
  await expect(page.locator('.mobile-hnote-still')).toHaveCount(0)
  // Once the screen has slid in (its rect is on-screen), the element under the
  // centre of the note area is the placeholder itself — nothing covers it.
  const topmost = () => page.getByTestId('hnote-canvas').evaluate((host) => {
    const r = host.getBoundingClientRect()
    const el = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2)
    return { left: r.left, height: r.height, testId: el?.getAttribute('data-testid') ?? el?.className }
  })
  await expect.poll(topmost).toMatchObject({ left: 0, testId: 'hnote-loading' })
  expect((await topmost()).height).toBeGreaterThan(100)
  await expect(page.locator('.mobile-hnote-still')).toHaveCount(0)
  // A blob that cannot be read (first-launch download still missing) with no
  // sync in flight: nothing more will arrive, so the page is shown as it is.
  await app.canvasEmit('readyChanged', { pageId: first.id, state: 'failed', ready: false, elapsedMs: 5 })
  await expect(loading).toHaveCount(0)
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  // Now that the canvas is shown, a sheet over it gets the still as before.
  await notebookAction(page, 'add page')
  const picker = page.getByRole('dialog', { name: 'add page', exact: true })
  await expect(picker).toBeVisible()
  await expect(page.locator('.mobile-hnote-still')).toHaveCount(1)
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await picker.getByRole('button', { name: 'done' }).click()
  await expect(page.locator('.mobile-hnote-still')).toHaveCount(0)
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await expect.poll(async () => (await app.canvas()).unmounts).toBe(2)

  // Safety net: a native view that never reports anything cannot leave
  // "loading…" up forever — the page is revealed after the wall-clock timeout.
  await page.getByRole('button', { name: 'new hnote (1)', exact: true }).click()
  await expect.poll(async () => (await app.canvas()).mounts).toBe(3)
  await expect(loading).toHaveText('loading…')
  await page.waitForTimeout(3000)
  await expect(loading).toHaveText('loading…')
  expect((await app.canvas()).props.hidden).toBe(true)
  await expect(loading).toHaveCount(0, { timeout: 3000 })
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(false)
  expect(app.logs.some((line) => line.includes('not ready after 4000 ms') && line.includes('showing it anyway'))).toBe(true)
  expect(app.errors).toEqual([])
})

test('cancelling export restores controls while old export files clean up independently', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(page)
  const exportButton = page.getByRole('button', { name: 'export pdf', exact: true })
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
    await page.getByRole('button', { name: 'eraser', exact: true }).click()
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
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(page)
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (1)')
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await newNotebook(page)
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (2)')
  // A third, infinite notebook exists but must never be offered as a move target.
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await newNotebook(page, { infinite: true })
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (3)')
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await page.getByRole('button', { name: 'new hnote (2)', exact: true }).click()
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (2)')
  const [target, source] = hnoteRows<{ id: string; title: string }>(app, "SELECT id, title FROM hnotes WHERE layout = 'pages' ORDER BY title")
  await expect.poll(() => pages(source.id).length).toBe(1)

  await notebookAction(page, 'pages')
  const manager = page.getByRole('dialog', { name: 'pages' })
  await expect.poll(async () => (await app.canvas()).props.hidden).toBe(true)
  await manager.getByRole('button', { name: '+ add' }).click()
  await page.getByRole('dialog', { name: 'new page template' }).getByRole('button', { name: 'grid dark' }).click()
  await manager.getByRole('button', { name: '+ add' }).click()
  await page.getByRole('dialog', { name: 'new page template' }).getByRole('button', { name: 'same as current' }).click()
  await expect(manager.getByRole('button', { name: /^page \d$/ })).toHaveCount(3)
  expect(pages(source.id).map((p) => p.template)).toEqual(['blank', 'grid-dark', 'blank'])
  await expect(manager.locator('.mobile-page-image[data-template=grid-dark]')).toHaveCount(1)

  // Drag sideways across the first two thumbnails in Select mode, then tap the third.
  await manager.getByRole('button', { name: 'select' }).click()
  const [a, b] = [await manager.getByRole('button', { name: 'page 1' }).boundingBox(), await manager.getByRole('button', { name: 'page 2' }).boundingBox()]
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
  await manager.getByRole('button', { name: 'page 3' }).click()
  await expect(manager.getByText('3 selected')).toBeVisible()
  await manager.getByRole('button', { name: 'page 3' }).click()
  await manager.getByRole('button', { name: 'duplicate' }).click()
  await expect(manager.getByRole('button', { name: /^page \d$/ })).toHaveCount(5)
  expect(pages(source.id).map((p) => p.template)).toEqual(['blank', 'blank', 'grid-dark', 'grid-dark', 'blank'])

  await manager.getByRole('button', { name: 'select' }).click()
  await manager.getByRole('button', { name: 'page 5' }).click()
  await manager.getByRole('button', { name: 'move to…' }).click()
  const moveSheet = page.getByRole('dialog', { name: 'move pages to' })
  await expect(moveSheet.getByRole('button', { name: /new hnote \(3\)/ })).toHaveCount(0)
  await expect(moveSheet.getByRole('button', { name: /new hnote/ })).toHaveCount(1)
  await moveSheet.getByRole('button', { name: target.title }).click()
  await expect.poll(() => [pages(source.id).length, pages(target.id).length]).toEqual([4, 2])

  await manager.getByRole('button', { name: 'select' }).click()
  await manager.getByRole('button', { name: 'page 4' }).click()
  await manager.getByRole('button', { name: 'delete', exact: true }).click()
  await page.getByRole('dialog', { name: 'delete pages' }).getByRole('button', { name: 'delete' }).click()
  await expect.poll(() => pages(source.id).length).toBe(3)

  // Tap a thumbnail (not selecting) → jump there and close.
  await manager.getByRole('button', { name: 'page 2' }).click()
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
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await expect(page.getByRole('button', { name: 'From the iPad', exact: true })).toBeVisible()
  expect(hnoteRows(app, "SELECT dirty FROM hnotes WHERE id = 'server-hnote'")).toEqual([{ dirty: 0 }])
  // The footer now says when, too ("Synced · 1d ago" for a day-old push).
  await expect(page.locator('.knowledge-vault [role=status]')).toHaveText(/^synced/)

  await newNotebook(page, { infinite: true })
  const [hnote] = hnoteRows<{ id: string }>(app, "SELECT id FROM hnotes WHERE id != 'server-hnote'")
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  await app.canvasEmit('drawingChanged', { pageId: pages(hnote.id)[0].id })
  await expect.poll(() => pages(hnote.id)[0].drawing_path).not.toBeNull()
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  // A quiet period after the last write, then the push runs by itself.
  await expect.poll(() => app.api.calls.some((c) => c.url === '/api/hnotes/sync/push'), { timeout: 15_000 }).toBe(true)
  const calls = app.api.calls.filter((c) => c.url.includes('/blobs/') || c.url.includes('/sync/push') && c.url.includes('hnotes'))
  expect(calls.map((c) => `${c.method} ${c.url.replace(/[0-9a-f-]{36}/g, 'ID')}`)).toEqual([
    'PUT /api/hnotes/ID/pages/ID/blobs/drawing',
    'PUT /api/hnotes/ID/pages/ID/blobs/preview',
    'POST /api/hnotes/sync/push',
  ])
  const pushed = JSON.parse(calls.at(-1)!.body).hnotes as { id: string; layout: string }[]
  expect(pushed.map((h) => h.id).sort()).toEqual([hnote.id, 'server-hnote'].sort())
  // The manifest carries the layout both ways: the new infinite note says so, the pre-layout server row defaults to pages.
  expect(Object.fromEntries(pushed.map((h) => [h.id, h.layout]))).toEqual({ [hnote.id]: 'infinite', 'server-hnote': 'pages' })
  // The footer now says when, too ("Synced · 1d ago" for a day-old push).
  await expect(page.locator('.knowledge-vault [role=status]')).toHaveText(/^synced/)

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
  await page.getByRole('menuitem', { name: 'delete', exact: true }).click()
  await page.getByRole('dialog', { name: 'delete notebook' }).getByRole('button', { name: 'delete' }).click()
  await expect(page.getByRole('button', { name: 'From the iPad', exact: true })).toHaveCount(0)
  expect(hnoteRows(app, "SELECT entity FROM tombstones WHERE id = 'server-hnote'")).toEqual([{ entity: 'hnote' }])
  expect(app.errors).toEqual([])
})

test('infinite note: chosen once at creation, one Freeform-style canvas filling the note area with no page chrome, template applies to it, tiled PDF export', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(page, { infinite: true })
  await expect(page.getByTestId('hnote-title')).toHaveText('new hnote (1)')
  const [hnote] = hnoteRows<{ id: string; layout: string }>(app, 'SELECT id, layout FROM hnotes')
  expect(hnote.layout).toBe('infinite')
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  // The native view is told it is laying out an infinite canvas that fills the
  // whole note area: its rect is the host's rect and there is no page chrome
  // (zero page margin and gap — a paged notebook gets 16 / 24). Panning and
  // growth in all four directions are native and covered by the simulator
  // self-test (`npm run test:ios`).
  await expect.poll(async () => (await app.canvas()).props.layout).toBe('infinite')
  await expect.poll(async () => (await page.getByTestId('hnote-canvas').boundingBox())!.x).toBe(0)
  const noteArea = (await page.getByTestId('hnote-canvas').boundingBox())!
  expect(noteArea.width).toBe(390)
  await expect.poll(async () => (await app.canvas()).props.rect).toEqual({ x: noteArea.x, y: noteArea.y, width: noteArea.width, height: noteArea.height })
  expect((await app.canvas()).props).toMatchObject({ pageMargin: 0, pageGap: 0 })

  // No page controls, no page manager, no PDF import; the template button beside the title styles the canvas.
  for (const absent of ['add page', 'pages', 'import pdf']) await expect(page.getByRole('button', { name: absent, exact: true })).toHaveCount(0)
  for (const present of ['add image', 'export pdf', 'canvas template']) await expect(page.getByRole('button', { name: present, exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'canvas template', exact: true }).click()
  const picker = page.getByRole('dialog', { name: 'canvas template' })
  await expect(picker.getByRole('button').filter({ hasNotText: /^done$/i })).toHaveText(['blank light', 'grid light', 'blank dark', 'grid dark'])
  await picker.getByRole('button', { name: 'grid dark' }).click()
  await expect.poll(() => pages(hnote.id)[0].template).toBe('grid-dark')
  await expect.poll(async () => (await app.canvas()).props.pages[0].template).toBe('grid-dark')

  // A pull past the bottom never adds a page (the canvas grows natively instead).
  await app.canvasEmit('requestCreatePage', {})
  await page.waitForTimeout(300)
  expect(pages(hnote.id).length).toBe(1)

  // Nothing after creation can turn it back into a notebook: no toggle in the
  // screen, and the row keeps its layout through every ordinary edit.
  await expect(page.getByRole('switch')).toHaveCount(0)
  await page.getByTestId('hnote-title').click()
  await page.getByRole('textbox', { name: 'notebook title' }).fill('Endless')
  await page.getByRole('textbox', { name: 'notebook title' }).press('Enter')
  await expect(page.getByTestId('hnote-title')).toHaveText('Endless')
  expect(hnoteRows(app, 'SELECT title, layout FROM hnotes')).toEqual([{ title: 'Endless', layout: 'infinite' }])

  // An image on the infinite canvas is sized against the page width (height = width × image aspect), not a Letter page.
  const imageChooser = page.waitForEvent('filechooser')
  await notebookAction(page, 'add image')
  await (await imageChooser).setFiles(fixture('attachment.png'))
  await expect.poll(() => hnoteRows(app, 'SELECT x, width FROM hnote_page_images')).toEqual([{ x: 0.3, width: 0.4 }])

  // Export tiles the one tall preview into Letter pages.
  const [only] = pages(hnote.id)
  await app.canvasEmit('drawingChanged', { pageId: only.id })
  await expect.poll(() => pages(hnote.id)[0].preview_path).not.toBeNull()
  await notebookAction(page, 'export pdf')
  await expect.poll(() => app.native.shared).toEqual([{ name: `Endless_${hnote.id}.pdf`, mime: 'application/pdf', size: expect.any(Number) }])
  const exportCall = (await app.canvas()).calls.find(([name]) => name === 'exportPagesToPdf')
  expect(exportCall?.[1]).toMatchObject({ pages: [expect.objectContaining({ tile: true })] })

  // Back on the list the sheet is the only place with the toggle, and it starts off again.
  await page.getByRole('button', { name: 'back to handwritten notes' }).click()
  await page.getByRole('button', { name: '+ new', exact: true }).click()
  await expect(page.getByRole('dialog', { name: 'new handwritten note' }).getByRole('switch')).toHaveAttribute('aria-checked', 'false')
  expect(app.errors).toEqual([])
})

test('shared library keeps notebook bookmarks/search separate, and media undo persists', async () => {
  app = await launch()
  const p = app.page
  await p.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(p)
  await expect(p.getByTestId('hnote-title')).toBeVisible()
  const [hnote] = hnoteRows<{ id: string }>(app, 'SELECT id FROM hnotes')
  await expect.poll(() => pages(hnote.id).length).toBe(1)
  const [first] = pages(hnote.id)
  await expect(p.getByRole('button', { name: 'undo', exact: true })).toBeDisabled()
  const chooser = p.waitForEvent('filechooser')
  await notebookAction(p, 'add image')
  await (await chooser).setFiles(fixture('attachment.png'))
  await expect.poll(async () => (await app.canvas()).props.pages[0].images.length).toBe(1)
  const image = (await app.canvas()).props.pages[0].images[0]
  await app.canvasEmit('imageDeleteRequested', { pageId: first.id, imageId: image.id })
  await expect.poll(() => hnoteRows(app, 'SELECT id FROM hnote_page_images').length).toBe(0)
  await app.canvasEmit('imagesRestored', { pageId: first.id, images: [image] })
  await expect.poll(() => hnoteRows(app, 'SELECT id FROM hnote_page_images')).toEqual([{ id: image.id }])
  await app.canvasEmit('drawingChanged', { pageId: first.id })
  // Export immediately: it must await the queued save and use refreshed URLs.
  await notebookAction(p, 'export pdf')
  await expect.poll(() => app.native.shared.length).toBe(1)
  expect(pages(hnote.id)[0].preview_path).not.toBeNull()
  await p.getByRole('button', { name: 'back to handwritten notes' }).click()
  const list = p.getByRole('complementary', { name: 'handwritten notes' })
  await list.locator('.knowledge-file-row').evaluate(async (row) => {
    const event = new Event('touchstart', { bubbles: true })
    Object.defineProperty(event, 'touches', { value: [{ clientX: 50, clientY: 50 }] })
    row.dispatchEvent(event)
    await new Promise((resolve) => setTimeout(resolve, 650))
    row.dispatchEvent(new Event('touchend', { bubbles: true }))
  })
  await p.getByRole('menuitem', { name: 'bookmark', exact: true }).click()
  await list.getByRole('button', { name: 'bookmarks', exact: true }).click()
  await expect(list.locator('.knowledge-file-row')).toHaveCount(1)
  await list.getByRole('button', { name: 'search handwritten notes', exact: true }).click()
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
  await p.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(p)
  await expect(p.getByTestId('hnote-title')).toBeVisible()
  for (const viewport of [{ width: 834, height: 1194 }, { width: 1194, height: 834 }]) {
    await p.setViewportSize(viewport)
    for (const tool of ['pen', 'eraser', 'lasso', 'undo', 'redo', 'add image', 'import pdf', 'export pdf', 'add page', 'pages']) {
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
  await expect(p.getByRole('button', { name: 'more notebook actions' })).toHaveCount(0)
  const header = p.locator('.mobile-hnote > header')
  await expect(header.getByRole('button', { name: 'add page', exact: true })).toBeVisible()
  await expect(header.getByRole('button', { name: 'pages', exact: true })).toBeVisible()
  const tools = p.locator('.mobile-hnote-row')
  for (const action of ['add image', 'import pdf', 'export pdf']) await expect(tools.getByRole('button', { name: action, exact: true })).toBeVisible()
  await notebookAction(p, 'pages')
  await expect(p.getByRole('dialog', { name: 'pages', exact: true })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('tool switches send only the ink (no page re-sync), and palm taps are ignored while the Pencil is down (#126)', async () => {
  app = await launch()
  const { page } = app
  await page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await newNotebook(page)
  await expect.poll(async () => (await app.canvas()).props.pages?.length).toBe(1)
  const pen = page.getByRole('button', { name: 'pen', exact: true })
  const eraser = page.getByRole('button', { name: 'eraser', exact: true })
  await expect(pen).toHaveAttribute('aria-pressed', 'true')

  // A tool / colour switch is one small update with just the ink: the pages
  // are not re-sent, so native does not re-sync every page view first.
  const before = (await app.canvas()).calls.length
  await eraser.click()
  await page.getByRole('button', { name: 'red', exact: true }).click()
  await expect.poll(async () => (await app.canvas()).props).toMatchObject({ tool: 'eraser', color: '#E11D2E' })
  const updates = (await app.canvas()).calls.slice(before).filter(([name]) => name === 'update').map(([, o]) => o as Record<string, unknown>)
  // (Layout `rect` updates from the screen settling may interleave; none carries pages.)
  const ink = updates.filter((o) => 'tool' in o || 'color' in o)
  expect(ink.length).toBeGreaterThan(0)
  for (const o of ink) expect(Object.keys(o).sort()).toEqual(['color', 'strokeWidth', 'tool'])
  expect(updates.filter((o) => 'pages' in o)).toEqual([])
  await pen.click()
  await expect(pen).toHaveAttribute('aria-pressed', 'true')

  // Pencil down on the native canvas: a palm's tap on the toolbar does nothing.
  await app.canvasEmit('pencilContact', { active: true })
  await eraser.click()
  await expect(pen).toHaveAttribute('aria-pressed', 'true')
  await expect(eraser).toHaveAttribute('aria-pressed', 'false')
  expect((await app.canvas()).props.tool).toBe('pen')
  // Pencil up: the same tap switches tools again.
  await app.canvasEmit('pencilContact', { active: false })
  await eraser.click()
  await expect(eraser).toHaveAttribute('aria-pressed', 'true')
  await expect.poll(async () => (await app.canvas()).props.tool).toBe('eraser')
  expect(app.errors).toEqual([])
})
