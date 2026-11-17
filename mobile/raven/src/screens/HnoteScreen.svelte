<script lang="ts">
  // Native PencilKit canvas with page controls beside the title and direct
  // media/export actions beside the writing tools. Saves locally, then syncs.
  // An "infinite" notebook (layout fixed at creation) is one Freeform-style
  // boundless canvas: it fills the whole note area (no page margins/gaps — the
  // native view slides a window over canvas space as you pan or zoom in any
  // direction), so no page indicator, page manager, pull-to-add or PDF import;
  // "canvas template" beside the title styles that whole canvas.
  import { onDestroy, onMount, tick, untrack } from 'svelte'
  import type { PluginListenerHandle } from '@capacitor/core'
  import { ChevronLeft, Eraser, Lasso, Pen, Redo2, Undo2 } from '@lucide/svelte'
  import { toast } from '@ui/lib/toast.svelte'
  import PageManager from '../components/PageManager.svelte'
  import { actionSheet, confirmDestructive } from '../lib/actionSheet.svelte'
  import { cacheUrl, webUrl } from '../lib/files'
  import { impact, notify } from '../lib/haptics'
  import { hnoteCanvas, twozeroNative, type CanvasPage, type CanvasProps, type HnoteCanvasTool } from '../lib/native'
  import { onAppState } from '../lib/device.svelte'
  import { installPalmGuard } from '../lib/penPriority'
  import { nav } from '../lib/nav.svelte'
  import { SCREEN_MS } from '../lib/screenTransition'
  import { PageSaveQueue } from '../hnotes/saveQueue'
  import { readString, writeString } from '@ui/lib/storage'
  import { listPages } from '../hnotes/repo'
  import { COLORS, DEFAULT_IMAGE_WIDTH_FRACTION, LOAD_GATE_TIMEOUT_MS, LOCAL_SAVE_DEBOUNCE_MS, MAX_ZOOM, MIN_ZOOM, PAGE_ASPECT_RATIO, PAGE_GAP, PAGE_MARGIN, PAGE_TEMPLATES, PDF_IMPORT_DPI, STROKE_WIDTHS } from '../hnotes/constants'
  import { addPageImage, restorePageImages, createPage, deletePage, deletePageImage, hnoteSync, importPdf, savePageDrawing, setPageTemplate, syncLabel, updateHnote, updatePageImage, useHnote, useHnotePages, useSyncStatus } from '../hnotes/data.svelte'
  import { fileToTemp, imageSize, sharePagesAsPdf } from '../hnotes/files'

  let { id }: { id: string } = $props()

  const hnote = useHnote(() => id)
  const pages = useHnotePages(() => id)
  const sync = useSyncStatus()
  const canvas = hnoteCanvas()
  const native = twozeroNative()
  let tool = $state<HnoteCanvasTool>('pen')
  let color = $state(readString('twozero.hnotes.color') ?? COLORS[0].hex)
  let strokeWidth = $state(Number(readString('twozero.hnotes.strokeWidth')) || STROKE_WIDTHS[1].value)
  let activePageId = $state<string | null>(null)
  let activePageIndex = $state(0)
  let histories = $state<Record<string, { canUndo: boolean; canRedo: boolean }>>({})
  let saving = $state(false)
  let saveError = $state<string | null>(null)
  let editingTitle = $state(false)
  let titleDraft = $state('')
  let managing = $state(false)
  let exporting = $state(false)
  let addingPage = $state(false)
  let host: HTMLDivElement | undefined = $state()
  let screenEl: HTMLDivElement | undefined = $state()
  let pdfInput: HTMLInputElement | undefined = $state()
  let imageInput: HTMLInputElement | undefined = $state()
  let mounted = $state(false)
  let requestedFirstPage = false
  let creatingOverscrollPage = false
  const saves = new PageSaveQueue(savePage, LOCAL_SAVE_DEBOUNCE_MS, (pending) => (saving = pending), () => {
    saveError = 'save failed — tap retry to save your changes.'
  })
  let canvasReady: Promise<void> = Promise.resolve()
  const pendingEdits = new Set<Promise<unknown>>()
  function edit(task: Promise<unknown>) {
    pendingEdits.add(task)
    void task.catch(() => { saveError = 'could not save the last edit. please try it again.' }).finally(() => pendingEdits.delete(task))
  }
  const composites = new Map<string, string>()
  $effect(() => { writeString('twozero.hnotes.color', color); writeString('twozero.hnotes.strokeWidth', String(strokeWidth)) })
  const title = $derived(hnote.data?.title ?? 'untitled')
  const infinite = $derived(hnote.data?.layout === 'infinite')
  // Image geometry is normalised to the page: (width, height) of a Letter page,
  // or (width, width) on an infinite canvas whose height keeps changing.
  const imageUnitAspect = $derived(infinite ? 1 : PAGE_ASPECT_RATIO)

  // JSON-plain copies: the Capacitor bridge can't carry Svelte state proxies.
  const plain = <T,>(value: T): T => JSON.parse(JSON.stringify(value))
  const groundPages = $derived<CanvasPage[]>((pages.data ?? []).map((p) => ({
    id: p.id,
    drawingUrl: p.drawingUrl ?? '',
    backgroundUrl: p.backgroundUrl ?? '',
    template: p.template ?? 'blank',
    images: p.images.map(({ id, url, x, y, width, height, rotation }) => ({ id, url, x, y, width, height, rotation })),
  })))
  // ── load gate ─────────────────────────────────────────────────────────
  // The native view reports the current page's load state (`readyChanged`):
  // its PKDrawing applied to a laid-out canvas, the PDF/template background
  // decoded, every image layer's bitmap in. Until the first "ready" the view
  // stays hidden (it is mounted hidden) and the host shows "loading…" — so the
  // page appears in one frame with all its content, never an empty canvas
  // that strokes and media pop into. Latched: later media edits don't re-gate.
  let canvasLoadState = $state<'loading' | 'ready' | 'failed'>('loading')
  let canvasLoaded = $state(false)
  // A "failed" load is a blob that could not be read: on a first launch that
  // is a download still in flight, so wait while sync runs (the next pages
  // push retries); once nothing is syncing, show the page as it is.
  const canvasShown = $derived(canvasLoaded || (canvasLoadState === 'failed' && sync.isSuccess && !sync.data?.syncing))
  const loadingDetail = $derived(canvasLoadState === 'failed' || sync.data?.syncing ? syncLabel(sync.data, hnoteSync.failed, hnoteSync.failure) : null)
  const hidden = $derived(managing || editingTitle || !!actionSheet.current || !canvasShown)
  // The canvas is a native view over the webview, so a web sheet can only be
  // seen if it is hidden — which left a black rectangle behind the sheet.
  // Show the page's own saved preview in its place while that is true — only
  // over an already-shown canvas: during the load gate the placeholder is the
  // whole point, and a contain-fit preview swapping to the live page at a
  // different framing would be exactly the pop the gate removes.
  const still = $derived(hidden && !managing && canvasShown ? (pages.data ?? []).find((p) => p.id === activePageId)?.previewUrl : null)
  // Safety net: whatever the native view reports (or fails to), the page is
  // revealed after LOAD_GATE_TIMEOUT_MS so a bug can never leave "loading…" up.
  let gateTimeout: ReturnType<typeof setTimeout> | undefined
  function armGateTimeout() {
    gateTimeout ??= setTimeout(() => {
      if (canvasShown) return
      console.warn(`hnote ${id}: page not ready after ${LOAD_GATE_TIMEOUT_MS} ms (${canvasLoadState}); showing it anyway`)
      canvasLoaded = true
    }, LOAD_GATE_TIMEOUT_MS)
  }

  function rect() {
    const box = host!.getBoundingClientRect()
    // The screen may be mid-push, or following a back-swipe: take the layer's
    // own slide back out so the native view lands where the host will settle.
    const layer = host!.closest<HTMLElement>('.mobile-layer')
    const slide = layer ? new DOMMatrixReadOnly(getComputedStyle(layer).transform).m41 : 0
    return { x: box.left - slide, y: box.top, width: box.width, height: box.height }
  }

  // A brand-new notebook has zero pages — give it one automatically; then default to page 1.
  $effect(() => {
    if (!pages.isSuccess) return
    const list = pages.data ?? []
    if (list.length === 0 && !requestedFirstPage) { requestedFirstPage = true; createPage.mutate(id, 'blank') }
    if (list.length && !list.some((p) => p.id === activePageId)) { activePageIndex = Math.min(activePageIndex, list.length - 1); activePageId = list[activePageIndex].id }
  })

  // Mount once pages exist and the host has its size; afterwards push prop
  // changes. Pages and the ink (tool/colour/width) go in SEPARATE updates: a
  // tool switch used to re-send every page, and native re-synced every page
  // view (background, template, drawing URL, image layers) on the main thread
  // before the new tool took — the pencil was dead for a beat after each
  // pen/eraser/lasso tap.
  let sentInk = ''
  const inkKey = (ink: Pick<CanvasProps, 'tool' | 'color' | 'strokeWidth'>) => `${ink.tool}|${ink.color}|${ink.strokeWidth}`
  $effect(() => {
    const groundProps: CanvasProps = { pages: groundPages }
    if (!host || !pages.isSuccess || !hnote.isSuccess) return
    if (!untrack(() => mounted)) {
      mounted = true
      // Mounted hidden: nothing of the canvas is visible before its page is loaded (see the load gate).
      armGateTimeout()
      const ink = untrack(() => ({ tool, color, strokeWidth }))
      sentInk = inkKey(ink)
      canvasReady = canvas.mount(plain({ rect: rect(), ...groundProps, ...ink, hidden: untrack(() => hidden), layout: infinite ? 'infinite' : 'pages', minZoom: MIN_ZOOM, maxZoom: MAX_ZOOM, pageAspectRatio: PAGE_ASPECT_RATIO, pageMargin: infinite ? 0 : PAGE_MARGIN, pageGap: infinite ? 0 : PAGE_GAP }))
    } else canvasReady = canvasReady.then(() => canvas.update(plain(groundProps)))
    // Ink, template and media must all reach desktop through a fresh composite.
    for (const page of groundPages) {
      const signature = JSON.stringify([page.template, page.backgroundUrl, page.images])
      const previous = composites.get(page.id)
      composites.set(page.id, signature)
      if ((previous !== undefined && previous !== signature) || (previous === undefined && !(pages.data ?? []).find((p) => p.id === page.id)?.previewUrl)) saves.schedule(page.id)
    }
    for (const pageId of composites.keys()) if (!groundPages.some((p) => p.id === pageId)) { composites.delete(pageId); saves.forget(pageId) }
  })
  $effect(() => {
    const ink = { tool, color, strokeWidth }
    if (!mounted || inkKey(ink) === sentInk) return
    sentInk = inkKey(ink)
    canvasReady = canvasReady.then(() => canvas.update(ink))
  })
  $effect(() => { if (mounted) void canvas.update({ hidden }) })

  let listeners: Promise<PluginListenerHandle>[] = []
  onMount(() => {
    const relayout = () => { if (mounted && host) void canvas.update({ rect: rect() }) }
    const observer = new ResizeObserver(relayout)
    observer.observe(host!)
    window.addEventListener('resize', relayout)
    // The screen slides in over the list, so the rect it first reports is
    // mid-transform. Place the native view again once the push has settled.
    const settled = setTimeout(relayout, SCREEN_MS + 20)
    // Palm rejection on the web half (toolbar/header): while the pencil is down
    // — on the native canvas or the page — palm touches do nothing.
    const palm = installPalmGuard(screenEl!)
    listeners = [
      canvas.addListener('pencilContact', ({ active }) => palm.setNativePen(active)),
      canvas.addListener('historyChanged', ({ pageId, canUndo, canRedo }) => { histories = { ...histories, [pageId]: { canUndo, canRedo } } }),
      canvas.addListener('readyChanged', ({ pageId, state, elapsedMs }) => {
        canvasLoadState = state
        if (state === 'ready' && !canvasLoaded) { canvasLoaded = true; console.info(`hnote ${id} page ${pageId} ready ${elapsedMs} ms after open`) }
      }),
      canvas.addListener('imagesRestored', ({ pageId, images }) => edit(restorePageImages.run(pageId, images))),
      canvas.addListener('drawingChanged', ({ pageId }) => scheduleSave(pageId)),
      canvas.addListener('activePageChange', ({ index }) => activePageChange(index)),
      canvas.addListener('requestCreatePage', () => overscrollCreatePage()),
      canvas.addListener('requestPenTool', () => (tool = 'pen')),
      canvas.addListener('pageLongPress', ({ pageId }) => void removePage(pageId)),
      canvas.addListener('imageTransformChanged', ({ imageId, x, y, width, height, rotation }) => edit(updatePageImage.run(imageId, { x, y, width, height, rotation }))),
      canvas.addListener('selectionScreenshot', ({ path }) => void shareScreenshot(path)),
      canvas.addListener('imageDeleteRequested', ({ imageId }) => edit(deletePageImage.run(imageId))),
      canvas.addListener('pasteImage', ({ pageId, path, aspectRatio, x, y }) => {
        const width = DEFAULT_IMAGE_WIDTH_FRACTION, height = width * imageUnitAspect * aspectRatio
        edit(addPageImage.run(pageId, path, { x: x - width / 2, y: y - height / 2, width, height }))
      }),
    ]
    // Backgrounding doesn't leave this screen; flush so debounced saves aren't lost.
    const offLifecycle = onAppState((active) => { if (!active) void flushAll().catch(() => {}) })
    return () => { palm.destroy(); clearTimeout(settled); observer.disconnect(); window.removeEventListener('resize', relayout); offLifecycle() }
  })
  onDestroy(() => {
    clearTimeout(gateTimeout)
    for (const l of listeners) void l.then((h) => h.remove())
    // Flush pending saves (they export from the live canvas), then take it down.
    void flushAll().catch(() => flushAll()).catch((err) => console.error('Could not save notebook on exit', err)).finally(() => canvas.unmount())
  })

  // ── saving ────────────────────────────────────────────────────────────
  async function savePage(pageId: string) {
    await canvasReady
    // Unique names + serial page saves prevent an older export consuming a
    // newer export's file while the native encoder finishes asynchronously.
    const version = crypto.randomUUID()
    const drawingTmp = cacheUrl(`hnote_${id}_page_${pageId}_${version}_drawing.bin`)
    const previewTmp = cacheUrl(`hnote_${id}_page_${pageId}_${version}_preview.png`)
    try {
      const exports = await Promise.allSettled([canvas.exportDrawingToFile({ pageId, path: drawingTmp }), canvas.exportPreviewToFile({ pageId, scale: 2, path: previewTmp })])
      for (const result of exports) if (result.status === 'rejected') throw result.reason
      await savePageDrawing.run(pageId, drawingTmp, previewTmp)
      saveError = null
    } finally {
      await Promise.all([drawingTmp, previewTmp].map((url) => native.fileRemove({ url }).catch(() => {})))
    }
  }
  const scheduleSave = (pageId: string) => saves.schedule(pageId)
  async function flushAll(): Promise<void> {
    try {
      while (pendingEdits.size) {
        const results = await Promise.allSettled([...pendingEdits])
        for (const result of results) if (result.status === 'rejected') throw result.reason
      }
      await tick()
      await canvasReady
      await saves.flush()
      saveError = null
    }
    catch (err) { saveError = 'save failed — tap retry to save your changes.'; throw err }
  }
  async function leave() {
    try { await flushAll(); nav.back() } catch { /* keep the canvas available for retry */ }
  }

  function activePageChange(index: number) {
    const list = pages.data ?? []
    const next = list[index]?.id
    if (!next) return
    // Flush any pending save for the page we're leaving.
    if (activePageId && activePageId !== next) void saves.flushPage(activePageId).catch(() => { saveError = 'save failed — tap retry to save your changes.' })
    activePageIndex = index
    activePageId = next
  }

  function overscrollCreatePage() {
    const list = pages.data ?? []
    if (infinite || !list.length || creatingOverscrollPage) return
    creatingOverscrollPage = true
    const template = list.find((p) => p.id === activePageId)?.template ?? 'blank'
    createPage.run(id, template)
      .then((page) => { activePageId = page.id; activePageIndex = list.length })
      .catch(() => {})
      .finally(() => (creatingOverscrollPage = false))
  }

  // ── toolbar actions ───────────────────────────────────────────────────
  async function importPdfFile(file: File) {
    // Rasterized fully on-device (PDFKit) — import works offline.
    const outputDir = cacheUrl(`hnote_${id}_pdf_import_${Date.now()}`)
    let pdf: string | undefined
    try {
      pdf = await fileToTemp(file)
      const { pagePaths } = await canvas.rasterizePdf({ path: pdf, outputDir, dpi: PDF_IMPORT_DPI })
      await importPdf.run(id, pagePaths)
    } catch (err) {
      console.error('PDF import failed', err)
      toast.error('import failed — could not import this pdf.')
    } finally {
      if (pdf) await native.fileRemove({ url: pdf }).catch(() => {})
      await native.fileRemove({ url: outputDir }).catch(() => {})
    }
  }

  async function addImageFile(file: File) {
    if (!activePageId) return
    let tmp: string | undefined
    try {
      const size = await imageSize(file)
      const width = DEFAULT_IMAGE_WIDTH_FRACTION
      // Image pixel aspect ratio → normalized page coordinates.
      const height = width * imageUnitAspect * (size.height / size.width)
      tmp = await fileToTemp(file)
      await addPageImage.run(activePageId, tmp, { x: 0.5 - width / 2, y: 0.5 - height / 2, width, height })
    } catch (err) {
      console.error('Add image failed', err)
      toast.error('add image failed — could not add this image.')
    } finally {
      if (tmp) await native.fileRemove({ url: tmp }).catch(() => {})
    }
  }

  async function exportPdf() {
    const list = pages.data ?? []
    if (!list.length || exporting) return
    exporting = true
    try {
      // Previews are what the PDF renders — persist any pending edits first.
      await flushAll()
      await sharePagesAsPdf(await listPages(id), `${hnote.data?.title ?? 'hnote'}_${id}.pdf`, { tile: infinite })
    } catch (err) {
      console.warn('Export PDF failed', err)
      toast.error('export failed — could not export this document.')
    } finally {
      exporting = false
    }
  }

  async function shareScreenshot(path: string) {
    try { await native.share({ url: path, mime: 'image/png' }) } catch (err) { console.warn('Share selection screenshot failed', err) } finally { void native.fileRemove({ url: path }).catch(() => {}) }
  }

  async function removePage(pageId: string) {
    // An infinite note is its single canvas; the two-finger long-press must never delete it.
    if (infinite) return
    notify('warning')
    if (await confirmDestructive('delete page', 'delete this page? this cannot be undone.', 'delete')) {
      try { await flushAll(); await deletePage.run(pageId); saves.forget(pageId) } catch { /* keep unsaved content */ }
    }
  }

  async function openPages() {
    try { await flushAll(); managing = true } catch { /* show the save error */ }
  }

  async function addPage() {
    if (addingPage || infinite) return
    addingPage = true
    try {
      const index = await actionSheet.choose('add page', PAGE_TEMPLATES.map((t) => ({ text: t.label })))
      const template = PAGE_TEMPLATES[index]
      if (!template) return
      await flushAll()
      const page = await createPage.run(id, template.value)
      await tick()
      await canvasReady
      const position = (pages.data ?? []).findIndex((p) => p.id === page.id)
      if (position >= 0) {
        activePageId = page.id
        activePageIndex = position
        await canvas.scrollToPage({ index: position, animated: true })
      }
    } catch { /* mutations and flush report the error */ }
    finally { addingPage = false }
  }

  // Only an infinite note keeps a template action after creation: its single
  // page is the whole canvas (paged notebooks pick a template per new page).
  async function pickCanvasTemplate() {
    if (!activePageId) return
    const pageId = activePageId
    const index = await actionSheet.choose('canvas template', PAGE_TEMPLATES.map((t) => ({ text: t.label })))
    const template = PAGE_TEMPLATES[index]
    if (template) edit(setPageTemplate.run(pageId, template.value))
  }

  function commitTitle() {
    editingTitle = false
    edit(updateHnote.run(id, { title: titleDraft.trim() || null }))
  }
  let titleInput: HTMLInputElement | undefined = $state()
  $effect(() => { if (editingTitle) void tick().then(() => titleInput?.focus()) })

  const picked = (fn: (file: File) => Promise<void>) => (event: Event & { currentTarget: HTMLInputElement }) => {
    const input = event.currentTarget
    const file = input.files?.[0]
    input.value = ''
    if (file) void fn(file)
  }
  const pageCount = $derived(pages.data?.length ?? 0)
  const stroke = $derived(STROKE_WIDTHS.find((w) => w.value === strokeWidth) ?? STROKE_WIDTHS[1])
  function stepWidth() {
    impact('light')
    strokeWidth = STROKE_WIDTHS[(STROKE_WIDTHS.indexOf(stroke) + 1) % STROKE_WIDTHS.length].value
  }
</script>

<input bind:this={pdfInput} type="file" aria-label="choose a pdf to import" accept="application/pdf" hidden onchange={picked(importPdfFile)} />
<input bind:this={imageInput} type="file" aria-label="choose an image" accept="image/*" hidden onchange={picked(addImageFile)} />

<div bind:this={screenEl} class="mobile-screen mobile-safe-top mobile-hnote">
  <header class="mobile-header">
    <button type="button" class="mobile-text-button" aria-label="back to handwritten notes" onclick={() => void leave()}><ChevronLeft size={20} /><span class="mobile-hnote-back-label">handwritten</span></button>
    <div class="mobile-hnote-heading">
      {#if editingTitle}
        <input bind:this={titleInput} class="mobile-title-input" aria-label="notebook title" placeholder="untitled" bind:value={titleDraft} onblur={commitTitle} onkeydown={(e) => { if (e.key === 'Enter') commitTitle() }} />
      {:else}
        <button type="button" class="mobile-header-title" aria-label="rename notebook" data-testid="hnote-title" onclick={() => { titleDraft = hnote.data?.title ?? ''; editingTitle = true }}>{title}</button>
      {/if}
      <span class="mobile-muted mobile-save-state" class:mobile-error-text={!!saveError} role="status">{saveError ? 'save failed' : saving ? 'saving…' : 'saved'}</span>
    </div>
    {#if infinite}
      <button type="button" class="mobile-hnote-action" aria-label="canvas template" disabled={!activePageId} onclick={() => { impact('light'); void pickCanvasTemplate() }}>template</button>
    {:else}
      <button type="button" class="mobile-hnote-action" aria-label="add page" disabled={addingPage || !pages.isSuccess} onclick={() => void addPage()}>+ page</button>
      <button type="button" class="mobile-hnote-action" aria-label="pages" title={'page ' + (activePageIndex + 1) + ' of ' + pageCount} disabled={!pageCount} onclick={() => { impact('light'); void openPages() }}>pages <span class="mobile-hnote-count">{pageCount ? activePageIndex + 1 : 0}/{pageCount}</span></button>
    {/if}
  </header>
  {#if saveError}<p role="alert" class="mobile-error">{saveError} <button type="button" onclick={() => void flushAll().catch(() => {})}>retry</button></p>{/if}
  <div class="mobile-hnote-toolbar">
    <div class="mobile-hnote-row">
      {#each [['pen', 'pen', Pen], ['eraser', 'eraser', Eraser], ['lasso', 'lasso', Lasso]] as const as [value, label, Icon] (value)}
        <button type="button" class="mobile-tool" aria-label={label} aria-pressed={tool === value} onclick={() => { impact('light'); tool = value }}><Icon size={19} /></button>
      {/each}
      <span class="mobile-divider" aria-hidden="true"></span>
      {#each COLORS as c (c.hex)}
        <button type="button" class="mobile-swatch" aria-label={c.label} aria-pressed={color === c.hex} style="--swatch: {c.hex}" onclick={() => { impact('light'); color = c.hex }}></button>
      {/each}
      <!-- One stepper instead of three unlabelled dots: it shows the current
           size and its initial, and tapping steps to the next one. -->
      <button type="button" class="mobile-tool mobile-width" aria-label={'stroke width: ' + stroke.label + ' (tap to change)'} onclick={stepWidth}>
        <span style="width: {stroke.value + 4}px; height: {stroke.value + 4}px"></span><small>{stroke.label[0]}</small>
      </button>
      <span class="mobile-grow"></span>
      <button type="button" class="mobile-tool" aria-label="undo" title="undo (two-finger double-tap)" disabled={!activePageId || !histories[activePageId]?.canUndo} onclick={() => activePageId && void canvas.undo({ pageId: activePageId })}><Undo2 size={19} /></button>
      <button type="button" class="mobile-tool" aria-label="redo" disabled={!activePageId || !histories[activePageId]?.canRedo} onclick={() => activePageId && void canvas.redo({ pageId: activePageId })}><Redo2 size={19} /></button>
      <span class="mobile-divider" aria-hidden="true"></span>
      <button type="button" class="mobile-hnote-action" aria-label="add image" disabled={!activePageId} onclick={() => imageInput?.click()}>+ image</button>
      {#if !infinite}<button type="button" class="mobile-hnote-action" aria-label="import pdf" onclick={() => pdfInput?.click()}>+ pdf</button>{/if}
      <button type="button" class="mobile-hnote-action" aria-label="export pdf" disabled={exporting || !pageCount} onclick={() => void exportPdf()}>{exporting ? 'exporting…' : 'export'}</button>
    </div>
  </div>
  <div bind:this={host} class="mobile-hnote-canvas" data-testid="hnote-canvas">
    {#if !canvasShown}<p class="mobile-hnote-loading" role="status" data-testid="hnote-loading">loading…{#if loadingDetail} · {loadingDetail}{/if}</p>{/if}
    {#if still}<img class="mobile-hnote-still" src={webUrl(still)} alt="" aria-hidden="true" />{/if}
  </div>
</div>

{#if managing && !infinite}
  <PageManager
    hnoteId={id}
    pages={pages.data ?? []}
    activePageTemplate={(pages.data ?? []).find((p) => p.id === activePageId)?.template ?? 'blank'}
    beforeAction={flushAll}
    onclose={() => (managing = false)}
    onjump={(index) => void canvas.scrollToPage({ index, animated: true })}
  />
{/if}
