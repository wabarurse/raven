<script lang="ts">
  // One handwritten notebook — port of the Expo app's HnoteEngine.native.tsx.
  // The drawing surface is the native PencilKit view (HnoteCanvas plugin)
  // laid over `host`; everything around it is Svelte: title and save state,
  // then ONE toolbar row — tools, colours and stroke width on the left, then
  // undo/redo, the page indicator (tap to jump) and "⋯" (import PDF, add
  // image, page template, pages, export PDF) on the right. Two rows ate ~15%
  // of the phone's screen. Drawings save locally (debounced) and sync
  // automatically.
  import { onDestroy, onMount, tick, untrack } from 'svelte'
  import type { PluginListenerHandle } from '@capacitor/core'
  import { ChevronLeft, Ellipsis, Eraser, Lasso, Pen, Redo2, Undo2 } from '@lucide/svelte'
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
  import { COLORS, DEFAULT_IMAGE_WIDTH_FRACTION, LOCAL_SAVE_DEBOUNCE_MS, MAX_ZOOM, MIN_ZOOM, PAGE_ASPECT_RATIO, PAGE_GAP, PAGE_MARGIN, PAGE_TEMPLATES, PDF_IMPORT_DPI, STROKE_WIDTHS } from '../hnotes/constants'
  import { addPageImage, createPage, deletePage, deletePageImage, importPdf, savePageDrawing, setPageTemplate, updateHnote, updatePageImage, useHnote, useHnotePages } from '../hnotes/data.svelte'
  import { fileToTemp, imageSize, sharePagesAsPdf } from '../hnotes/files'

  let { id }: { id: string } = $props()

  const hnote = useHnote(() => id)
  const pages = useHnotePages(() => id)
  const canvas = hnoteCanvas()
  const native = twozeroNative()
  let tool = $state<HnoteCanvasTool>('pen')
  let color = $state(COLORS[0].hex)
  let strokeWidth = $state(STROKE_WIDTHS[1].value)
  let activePageId = $state<string | null>(null)
  let activePageIndex = $state(0)
  let saving = $state(new Set<string>())
  let saveError = $state<string | null>(null)
  let editingTitle = $state(false)
  let titleDraft = $state('')
  let managing = $state(false)
  let exporting = $state(false)
  let host: HTMLDivElement | undefined = $state()
  let screenEl: HTMLDivElement | undefined = $state()
  let pdfInput: HTMLInputElement | undefined = $state()
  let imageInput: HTMLInputElement | undefined = $state()
  let mounted = $state(false)
  let requestedFirstPage = false
  let creatingOverscrollPage = false
  const timers = new Map<string, ReturnType<typeof setTimeout>>()
  const title = $derived(hnote.data?.title ?? 'untitled')

  // JSON-plain copies: the Capacitor bridge can't carry Svelte state proxies.
  const plain = <T,>(value: T): T => JSON.parse(JSON.stringify(value))
  const groundPages = $derived<CanvasPage[]>((pages.data ?? []).map((p) => ({
    id: p.id,
    drawingUrl: p.drawingUrl ?? '',
    backgroundUrl: p.backgroundUrl ?? '',
    template: p.template ?? 'blank',
    images: p.images.map(({ id, url, x, y, width, height, rotation }) => ({ id, url, x, y, width, height, rotation })),
  })))
  const hidden = $derived(managing || editingTitle || !!actionSheet.current)
  // The canvas is a native view over the webview, so a web sheet can only be
  // seen if it is hidden — which left a black rectangle behind the sheet.
  // Show the page's own saved preview in its place while that is true.
  const still = $derived(hidden && !managing ? (pages.data ?? []).find((p) => p.id === activePageId)?.previewUrl : null)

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
    if (activePageId === null && list.length) activePageId = list[0].id
  })

  // Mount once pages exist and the host has its size; afterwards push prop
  // changes. Pages and the ink (tool/colour/width) go in SEPARATE updates: a
  // tool switch used to re-send every page, and native re-synced every page
  // view (image layers, display scale) on the main thread before the new tool
  // took — the pencil was dead for a beat after each pen/eraser/lasso tap.
  let sentInk = ''
  const inkKey = (ink: Pick<CanvasProps, 'tool' | 'color' | 'strokeWidth'>) => `${ink.tool}|${ink.color}|${ink.strokeWidth}`
  $effect(() => {
    const groundProps = { pages: groundPages }
    if (!host || !pages.isSuccess) return
    if (!untrack(() => mounted)) {
      mounted = true
      const ink = untrack(() => ({ tool, color, strokeWidth }))
      sentInk = inkKey(ink)
      void canvas.mount(plain({ rect: rect(), ...groundProps, ...ink, minZoom: MIN_ZOOM, maxZoom: MAX_ZOOM, pageAspectRatio: PAGE_ASPECT_RATIO, pageMargin: PAGE_MARGIN, pageGap: PAGE_GAP }))
    } else void canvas.update(plain(groundProps))
  })
  $effect(() => {
    const ink = { tool, color, strokeWidth }
    if (!mounted || inkKey(ink) === sentInk) return
    sentInk = inkKey(ink)
    void canvas.update(ink)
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
      canvas.addListener('drawingChanged', ({ pageId }) => scheduleSave(pageId)),
      canvas.addListener('activePageChange', ({ index }) => activePageChange(index)),
      canvas.addListener('requestCreatePage', () => overscrollCreatePage()),
      canvas.addListener('requestPenTool', () => (tool = 'pen')),
      canvas.addListener('pageLongPress', ({ pageId }) => void removePage(pageId)),
      canvas.addListener('imageTransformChanged', ({ imageId, x, y, width, height, rotation }) => updatePageImage.mutate(imageId, { x, y, width, height, rotation })),
      canvas.addListener('selectionScreenshot', ({ path }) => void shareScreenshot(path)),
      canvas.addListener('imageDeleteRequested', ({ imageId }) => deletePageImage.mutate(imageId)),
      canvas.addListener('pasteImage', ({ pageId, path, aspectRatio, x, y }) => {
        const width = DEFAULT_IMAGE_WIDTH_FRACTION, height = width * PAGE_ASPECT_RATIO * aspectRatio
        addPageImage.run(pageId, path, { x: x - width / 2, y: y - height / 2, width, height }).catch((err) => console.error('Paste image failed', err))
      }),
    ]
    // Backgrounding doesn't leave this screen; flush so debounced saves aren't lost.
    const offLifecycle = onAppState((active) => { if (!active) void flushAll() })
    return () => { palm.destroy(); clearTimeout(settled); observer.disconnect(); window.removeEventListener('resize', relayout); offLifecycle() }
  })
  onDestroy(() => {
    for (const l of listeners) void l.then((h) => h.remove())
    // Flush pending saves (they export from the live canvas), then take it down.
    void flushAll().finally(() => canvas.unmount())
  })

  // ── saving ────────────────────────────────────────────────────────────
  async function savePage(pageId: string) {
    saving = new Set(saving).add(pageId)
    saveError = null
    try {
      // Native exports straight to temp files; the repo moves them into the blob store.
      const drawingTmp = cacheUrl(`hnote_${id}_page_${pageId}_drawing.bin`)
      const previewTmp = cacheUrl(`hnote_${id}_page_${pageId}_preview.png`)
      await Promise.all([canvas.exportDrawingToFile({ pageId, path: drawingTmp }), canvas.exportPreviewToFile({ pageId, scale: 2, path: previewTmp })])
      await savePageDrawing.run(pageId, drawingTmp, previewTmp)
    } catch (err) {
      console.error('Auto-save failed', err)
      saveError = 'save failed — will retry on next change'
    } finally {
      const next = new Set(saving)
      next.delete(pageId)
      saving = next
    }
  }
  function scheduleSave(pageId: string) {
    clearTimeout(timers.get(pageId))
    timers.set(pageId, setTimeout(() => { timers.delete(pageId); void savePage(pageId) }, LOCAL_SAVE_DEBOUNCE_MS))
  }
  function flushAll(): Promise<unknown> {
    const pending = [...timers.keys()]
    for (const pageId of pending) { clearTimeout(timers.get(pageId)); timers.delete(pageId) }
    return Promise.all(pending.map(savePage))
  }

  function activePageChange(index: number) {
    const list = pages.data ?? []
    const next = list[index]?.id
    if (!next) return
    // Flush any pending save for the page we're leaving.
    if (activePageId && activePageId !== next && timers.has(activePageId)) {
      clearTimeout(timers.get(activePageId))
      timers.delete(activePageId)
      void savePage(activePageId)
    }
    activePageIndex = index
    activePageId = next
  }

  function overscrollCreatePage() {
    const list = pages.data ?? []
    if (!list.length || creatingOverscrollPage) return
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
      const height = width * PAGE_ASPECT_RATIO * (size.height / size.width)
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
      await sharePagesAsPdf(list, `${hnote.data?.title ?? 'hnote'}_${id}.pdf`)
    } catch (err) {
      console.warn('Export PDF failed', err)
      toast.error('export failed — could not export this document.')
    } finally {
      exporting = false
    }
  }

  async function shareScreenshot(path: string) {
    try { await native.share({ url: path, mime: 'image/png' }) } catch (err) { console.warn('Share selection screenshot failed', err) } finally { await native.fileRemove({ url: path }).catch(() => {}) }
  }

  async function removePage(pageId: string) {
    notify('warning')
    if (await confirmDestructive('delete page', 'delete this page? this cannot be undone.', 'delete')) deletePage.mutate(pageId)
  }

  async function more() {
    const index = await actionSheet.choose(undefined, [{ text: 'import pdf' }, { text: 'add image' }, { text: 'page template' }, { text: 'pages' }, { text: exporting ? 'exporting…' : 'export pdf', disabled: exporting }])
    if (index === 0) pdfInput?.click()
    else if (index === 1) imageInput?.click()
    else if (index === 2) void pickTemplate()
    else if (index === 3) managing = true
    else if (index === 4) void exportPdf()
  }

  async function pickTemplate() {
    if (!activePageId) return
    const pageId = activePageId
    const index = await actionSheet.choose('page template', PAGE_TEMPLATES.map((t) => ({ text: t.label })))
    const template = PAGE_TEMPLATES[index]
    if (template) setPageTemplate.mutate(pageId, template.value)
  }

  function commitTitle() {
    editingTitle = false
    updateHnote.mutate(id, { title: titleDraft.trim() || null })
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
    <button type="button" class="mobile-text-button" aria-label="back to handwritten notes" onclick={() => nav.back()}><ChevronLeft size={20} />handwritten</button>
    {#if editingTitle}
      <input bind:this={titleInput} class="mobile-title-input" aria-label="notebook title" placeholder="untitled" bind:value={titleDraft} onblur={commitTitle} onkeydown={(e) => { if (e.key === 'Enter') commitTitle() }} />
    {:else}
      <button type="button" class="mobile-header-title" aria-label="rename notebook" data-testid="hnote-title" onclick={() => { titleDraft = hnote.data?.title ?? ''; editingTitle = true }}>{title}</button>
    {/if}
    <span class="mobile-muted mobile-save-state" class:mobile-error-text={!!saveError} role="status">{saveError ? 'save failed' : saving.size ? 'saving…' : 'saved'}</span>
  </header>
  {#if saveError}<p role="alert" class="mobile-error">{saveError}</p>{/if}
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
      <button type="button" class="mobile-tool" aria-label="undo" onclick={() => activePageId && void canvas.undo({ pageId: activePageId })}><Undo2 size={19} /></button>
      <button type="button" class="mobile-tool" aria-label="redo" onclick={() => activePageId && void canvas.redo({ pageId: activePageId })}><Redo2 size={19} /></button>
      {#if pageCount}
        <button type="button" class="mobile-page-indicator" aria-label={'page ' + (activePageIndex + 1) + ' of ' + pageCount + ' — open pages'} onclick={() => { impact('light'); managing = true }}>{activePageIndex + 1}/{pageCount}</button>
      {/if}
      <button type="button" class="mobile-tool" aria-label="more notebook actions" onclick={() => void more()}><Ellipsis size={19} /></button>
    </div>
  </div>
  <div bind:this={host} class="mobile-hnote-canvas" data-testid="hnote-canvas">
    {#if !pages.isSuccess}<p class="mobile-center"><span class="mobile-spinner" aria-hidden="true"></span></p>{/if}
    {#if still}<img class="mobile-hnote-still" src={webUrl(still)} alt="" aria-hidden="true" />{/if}
  </div>
</div>

{#if managing}
  <PageManager
    hnoteId={id}
    pages={pages.data ?? []}
    activePageTemplate={(pages.data ?? []).find((p) => p.id === activePageId)?.template ?? 'blank'}
    onclose={() => (managing = false)}
    onjump={(index) => void canvas.scrollToPage({ index, animated: true })}
  />
{/if}
