<script lang="ts">
  // One handwritten notebook — port of the Expo app's HnoteEngine.native.tsx.
  // The drawing surface is the native PencilKit view (HnoteCanvas plugin)
  // laid over `host`; everything around it is Svelte: title, page counter,
  // save state, link picker, tools, colours, widths, undo/redo, PDF import,
  // images, page templates, the page manager and PDF export. Drawings save
  // locally (debounced) and sync later.
  import { onDestroy, onMount, tick } from 'svelte'
  import type { PluginListenerHandle } from '@capacitor/core'
  import { ChevronLeft } from '@lucide/svelte'
  import LinkPicker from '@ui/components/LinkPicker.svelte'
  import { toast } from '@ui/lib/toast.svelte'
  import PageManager from '../components/PageManager.svelte'
  import { actionSheet, confirmDestructive } from '../lib/actionSheet.svelte'
  import { cacheUrl } from '../lib/files'
  import { hnoteCanvas, twozeroNative, type CanvasPage, type CanvasProps, type HnoteCanvasTool } from '../lib/native'
  import { onAppState } from '../lib/device.svelte'
  import { nav } from '../lib/nav.svelte'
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
  let linking = $state(false)
  let managing = $state(false)
  let exporting = $state(false)
  let host: HTMLDivElement | undefined = $state()
  let pdfInput: HTMLInputElement | undefined = $state()
  let imageInput: HTMLInputElement | undefined = $state()
  let mounted = $state(false)
  let requestedFirstPage = false
  let creatingOverscrollPage = false
  const timers = new Map<string, ReturnType<typeof setTimeout>>()
  const title = $derived(hnote.data?.title ?? 'Untitled')

  // JSON-plain copies: the Capacitor bridge can't carry Svelte state proxies.
  const plain = <T,>(value: T): T => JSON.parse(JSON.stringify(value))
  const groundPages = $derived<CanvasPage[]>((pages.data ?? []).map((p) => ({
    id: p.id,
    drawingUrl: p.drawingUrl ?? '',
    backgroundUrl: p.backgroundUrl ?? '',
    template: p.template ?? 'blank',
    images: p.images.map(({ id, url, x, y, width, height, rotation }) => ({ id, url, x, y, width, height, rotation })),
  })))
  const hidden = $derived(linking || managing || editingTitle || !!actionSheet.current)

  function rect() {
    const box = host!.getBoundingClientRect()
    return { x: box.left, y: box.top, width: box.width, height: box.height }
  }

  // A brand-new notebook has zero pages — give it one automatically; then default to page 1.
  $effect(() => {
    if (!pages.isSuccess) return
    const list = pages.data ?? []
    if (list.length === 0 && !requestedFirstPage) { requestedFirstPage = true; createPage.mutate(id, 'blank') }
    if (activePageId === null && list.length) activePageId = list[0].id
  })

  // Mount once pages exist and the host has its size; afterwards push prop changes.
  $effect(() => {
    const props: CanvasProps = { pages: groundPages, tool, color, strokeWidth }
    if (!host || !pages.isSuccess) return
    if (!mounted) {
      mounted = true
      void canvas.mount(plain({ rect: rect(), ...props, minZoom: MIN_ZOOM, maxZoom: MAX_ZOOM, pageAspectRatio: PAGE_ASPECT_RATIO, pageMargin: PAGE_MARGIN, pageGap: PAGE_GAP }))
    } else void canvas.update(plain(props))
  })
  $effect(() => { if (mounted) void canvas.update({ hidden }) })

  let listeners: Promise<PluginListenerHandle>[] = []
  onMount(() => {
    const relayout = () => { if (mounted && host) void canvas.update({ rect: rect() }) }
    const observer = new ResizeObserver(relayout)
    observer.observe(host!)
    window.addEventListener('resize', relayout)
    listeners = [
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
    return () => { observer.disconnect(); window.removeEventListener('resize', relayout); offLifecycle() }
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
      saveError = 'Save failed — will retry on next change'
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
      toast.error('Import failed — could not import this PDF.')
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
      toast.error('Add image failed — could not add this image.')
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
      toast.error('Export failed — could not export this document.')
    } finally {
      exporting = false
    }
  }

  async function shareScreenshot(path: string) {
    try { await native.share({ url: path, mime: 'image/png' }) } catch (err) { console.warn('Share selection screenshot failed', err) } finally { await native.fileRemove({ url: path }).catch(() => {}) }
  }

  async function removePage(pageId: string) {
    if (await confirmDestructive('Delete Page', 'Delete this page? This cannot be undone.', 'Delete')) deletePage.mutate(pageId)
  }

  async function pickTemplate() {
    if (!activePageId) return
    const pageId = activePageId
    const index = await actionSheet.choose('Page Template', PAGE_TEMPLATES.map((t) => ({ text: t.label })))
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
</script>

<input bind:this={pdfInput} type="file" aria-label="Choose a PDF to import" accept="application/pdf" hidden onchange={picked(importPdfFile)} />
<input bind:this={imageInput} type="file" aria-label="Choose an image" accept="image/*" hidden onchange={picked(addImageFile)} />

<div class="mobile-screen mobile-safe-top mobile-hnote">
  <header class="mobile-note-header">
    <button type="button" class="mobile-text-button" aria-label="Back to handwritten notes" onclick={() => nav.back()}><ChevronLeft size={18} />Handwritten</button>
    {#if editingTitle}
      <input bind:this={titleInput} class="mobile-title-input" aria-label="Notebook title" placeholder="Untitled" bind:value={titleDraft} onblur={commitTitle} onkeydown={(e) => { if (e.key === 'Enter') commitTitle() }} />
    {:else}
      <button type="button" class="mobile-note-title" aria-label="Rename notebook" data-testid="hnote-title" onclick={() => { titleDraft = hnote.data?.title ?? ''; editingTitle = true }}>{title}</button>
    {/if}
  </header>
  <div class="mobile-hnote-toolbar">
    <div class="mobile-hnote-row">
      {#if pageCount}<span class="mobile-muted mobile-grow">Page {activePageIndex + 1} of {pageCount}</span>{:else}<span class="mobile-grow"></span>{/if}
      <span class="mobile-muted" class:mobile-error-text={!!saveError} role="status">{saveError ?? (saving.size ? 'Saving…' : 'Saved')}</span>
      <button type="button" class="mobile-chip" onclick={() => (linking = true)}>Link...</button>
    </div>
    <div class="mobile-hnote-row mobile-scroll-row">
      <div class="mobile-tool-group">
        {#each [['pen', '✏️ Pen'], ['eraser', '⌫ Eraser'], ['lasso', '◯ Lasso']] as const as [value, label] (value)}
          <button type="button" class="mobile-chip" aria-pressed={tool === value} onclick={() => (tool = value)}>{label}</button>
        {/each}
      </div>
      <div class="mobile-tool-group">
        {#each COLORS as c (c.hex)}
          <button type="button" class="mobile-swatch" aria-label={c.label} aria-pressed={color === c.hex} style="background: {c.hex}" onclick={() => (color = c.hex)}></button>
        {/each}
      </div>
      <div class="mobile-tool-group">
        {#each STROKE_WIDTHS as w (w.value)}
          <button type="button" class="mobile-chip mobile-width" aria-label={w.label + ' stroke'} aria-pressed={strokeWidth === w.value} onclick={() => (strokeWidth = w.value)}><span style="width: {w.value + 4}px; height: {w.value + 4}px"></span></button>
        {/each}
      </div>
      <div class="mobile-tool-group">
        <button type="button" class="mobile-chip" onclick={() => activePageId && void canvas.undo({ pageId: activePageId })}>↩ Undo</button>
        <button type="button" class="mobile-chip" onclick={() => activePageId && void canvas.redo({ pageId: activePageId })}>↪ Redo</button>
      </div>
      <div class="mobile-tool-group">
        <button type="button" class="mobile-chip" onclick={() => pdfInput?.click()}>📄 Import PDF</button>
        <button type="button" class="mobile-chip" onclick={() => imageInput?.click()}>🖼 Add Image</button>
        <button type="button" class="mobile-chip" onclick={() => void pickTemplate()}>▦ Template</button>
        <button type="button" class="mobile-chip" onclick={() => (managing = true)}>▦ Pages</button>
        <button type="button" class="mobile-chip" disabled={exporting} onclick={() => void exportPdf()}>{exporting ? 'Exporting…' : '⇪ Export PDF'}</button>
      </div>
    </div>
  </div>
  <div bind:this={host} class="mobile-hnote-canvas" data-testid="hnote-canvas">
    {#if !pages.isSuccess}<p class="mobile-center"><span class="mobile-spinner" aria-hidden="true"></span></p>{/if}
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
{#if linking}<LinkPicker entityType="hnote" entityId={id} onclose={() => (linking = false)} />{/if}
