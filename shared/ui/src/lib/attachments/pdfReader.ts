import { attachmentLink, attachmentPosition, type AttachmentTarget } from '@notes-engine/attachments'
import { acquireAttachment, attachmentMessage, button, copyAttachmentText, shareAttachment } from './runtime'
import { loadPdf, TextLayer, type PDFDocumentProxy, type RenderTask } from './pdf'
import 'pdfjs-dist/web/pdf_viewer.css'
import './attachments.css'

type Position = { page: number; zoom: number }
const positions = new Map<string, Position>()
export function pdfPosition(src: string): Position { return positions.get(src.split('#')[0]) ?? { page: attachmentPosition(src).page, zoom: 1 } }
type Options = { expanded?: boolean; onExpand?: () => void }
export function createPdfReader(target: AttachmentTarget, options: Options = {}) {
  const root = document.createElement('div'); root.className = 'attachment-pdf'; root.setAttribute('aria-label', target.label)
  const toolbar = document.createElement('div'); toolbar.className = 'attachment-toolbar'; toolbar.setAttribute('role', 'toolbar'); toolbar.setAttribute('aria-label', 'pdf controls')
  const scroller = document.createElement('div'); scroller.className = 'attachment-pdf-scroll pdfViewer'; scroller.tabIndex = 0
  const status = document.createElement('div'); status.className = 'attachment-status'; status.setAttribute('role', 'status')
  const search = document.createElement('div'); search.className = 'attachment-search'; search.hidden = true
  const sidebar = document.createElement('div'); sidebar.className = 'attachment-outline'; sidebar.hidden = true
  const content = document.createElement('div'); content.className = 'attachment-pdf-content'; content.append(sidebar, scroller)
  root.append(toolbar, search, status, content)
  let disposed = false, generation = 0, searchGeneration = 0
  let pdf: PDFDocumentProxy | undefined
  let loading: ReturnType<typeof loadPdf> | undefined
  let resource: Awaited<ReturnType<typeof acquireAttachment>> | undefined
  let { page: currentPage, zoom } = { ...pdfPosition(target.src), ...(target.src.includes('#') ? { page: attachmentPosition(target.src).page } : {}) }
  let matches: { page: number; text: string }[] = [], matchIndex = 0
  const pages: HTMLDivElement[] = []
  const rendered = new Map<number, { canvas: HTMLCanvasElement; task?: RenderTask; text?: TextLayer }>()
  const rendering = new Set<number>()
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) if (entry.isIntersecting) void renderPage(Number((entry.target as HTMLElement).dataset.page))
  }, { root: scroller, rootMargin: '500px 0px' })
  const pageInput = document.createElement('input'); pageInput.type = 'number'; pageInput.min = '1'; pageInput.value = String(currentPage); pageInput.setAttribute('aria-label', 'pdf page number')
  const count = document.createElement('span'); count.textContent = '/ …'
  const zoomLabel = document.createElement('span'); zoomLabel.className = 'attachment-zoom'
  const searchInput = document.createElement('input'); searchInput.type = 'search'; searchInput.placeholder = 'search pdf'; searchInput.setAttribute('aria-label', 'search pdf')
  const searchCount = document.createElement('span'); searchCount.setAttribute('aria-live', 'polite')
  const message = (text: string) => { status.replaceChildren(); status.textContent = text; status.hidden = !text }
  const remember = () => { positions.set(target.src.split('#')[0], { page: currentPage, zoom }); if (positions.size > 100) positions.delete(positions.keys().next().value!) }
  const selection = () => {
    const selected = window.getSelection()
    if (!selected?.rangeCount || selected.isCollapsed) return null
    const range = selected.getRangeAt(0)
    const parent = range.startContainer.nodeType === Node.ELEMENT_NODE ? range.startContainer as Element : range.startContainer.parentElement
    const layer = parent?.closest<HTMLElement>('.textLayer')
    if (!layer || !root.contains(layer) || !layer.contains(range.endContainer)) return null
    const prefix = document.createRange(); prefix.selectNodeContents(layer); prefix.setEnd(range.startContainer, range.startOffset)
    const start = prefix.toString().length
    return { page: Number(layer.parentElement!.dataset.page), selection: [start, start + range.toString().length] as [number, number], text: range.toString() }
  }
  let savedSelection: ReturnType<typeof selection> = null
  const captureSelection = () => { const value = selection(); if (value) savedSelection = value }
  root.addEventListener('pointerup', captureSelection)
  const copy = async (quote = false) => {
    const selected = selection() ?? savedSelection
    const link = attachmentLink(target, selected ?? { page: currentPage })
    try { await copyAttachmentText(quote && selected ? '> ' + selected.text.replace(/\n/g, '\n> ') + '\n\n' + link : link); message(quote ? 'quote copied' : 'link copied') } catch (e) { message(attachmentMessage(e)) }
  }
  const showSearch = () => { search.hidden = !search.hidden; if (!search.hidden) searchInput.focus() }
  toolbar.append(
    button('pdf outline', '☰', () => { sidebar.hidden = !sidebar.hidden; resize() }),
    button('previous pdf page', '‹', () => goTo(currentPage - 1)), pageInput, count,
    button('next pdf page', '›', () => goTo(currentPage + 1)),
    button('zoom out', '−', () => setZoom(zoom / 1.25)), zoomLabel,
    button('zoom in', '+', () => setZoom(zoom * 1.25)),
    button('fit width', '↔', () => setZoom(1)),
    button('find in pdf', '⌕', showSearch),
  )
  const more = document.createElement('details'); more.className = 'attachment-more'
  const summary = document.createElement('summary'); summary.textContent = '⋯'; summary.setAttribute('aria-label', 'pdf actions')
  const actions = document.createElement('div'); actions.className = 'attachment-actions'
  actions.append(button('copy link to page or selection', 'copy link', () => { more.open = false; void copy() }), button('copy quote with link', 'copy quote', () => { more.open = false; void copy(true) }), button('share pdf', 'save / share original', () => { more.open = false; void shareAttachment(target).catch(e => message(attachmentMessage(e))) }))
  more.append(summary, actions); toolbar.append(more)
  if (options.onExpand) toolbar.append(button('open preview', '⤢', options.onExpand))
  search.append(searchInput, searchCount, button('previous pdf match', '↑', () => jumpMatch(-1)), button('next pdf match', '↓', () => jumpMatch(1)), button('close pdf search', '×', () => { search.hidden = true; scroller.focus() }))
  pageInput.addEventListener('change', () => goTo(Number(pageInput.value)))
  pageInput.addEventListener('keydown', event => { if (event.key === 'Enter') { event.stopPropagation(); goTo(Number(pageInput.value)); scroller.focus() } })
  root.addEventListener('keydown', event => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f') { event.preventDefault(); event.stopPropagation(); search.hidden = false; searchInput.focus() }
    if (event.key === 'Escape' && !search.hidden) { event.preventDefault(); event.stopPropagation(); search.hidden = true; scroller.focus() }
  })
  searchInput.addEventListener('input', () => { void find() })
  searchInput.addEventListener('keydown', event => { if (event.key === 'Enter') { event.preventDefault(); jumpMatch(event.shiftKey ? -1 : 1) } })
  let positioning = false, scrollSequence = 0
  const onScroll = () => {
    if (positioning) return
    const top = scroller.scrollTop, bottom = top + scroller.clientHeight
    let bestPage = currentPage, bestVisible = 0
    for (const [index, page] of pages.entries()) { const visible = Math.max(0, Math.min(bottom, page.offsetTop + page.offsetHeight) - Math.max(top, page.offsetTop)); if (visible > bestVisible + 1) { bestVisible = visible; bestPage = index + 1 } }
    if (bestVisible > 0) { currentPage = bestPage; pageInput.value = String(currentPage); remember() }
    // Keep only a few canvases/text layers. Long PDFs must not allocate a full-document bitmap.
    for (const [number, renderedPage] of rendered) if (Math.abs(number - currentPage) > 3) {
      renderedPage.task?.cancel(); renderedPage.text?.cancel(); renderedPage.canvas.width = renderedPage.canvas.height = 0
      pages[number - 1]?.replaceChildren(); rendered.delete(number)
    }
  }
  scroller.addEventListener('scroll', onScroll, { passive: true })
  const resizeObserver = new ResizeObserver(() => resize()); resizeObserver.observe(scroller)
  let lastWidth = 0
  function resize() {
    const width = Math.max(160, scroller.clientWidth - 24)
    if (Math.abs(width - lastWidth) < 2) return
    lastWidth = width; invalidate()
  }
  function invalidate() {
    positioning = true
    generation++
    for (const item of rendered.values()) { item.task?.cancel(); item.text?.cancel(); item.canvas.width = item.canvas.height = 0 }
    rendered.clear(); rendering.clear()
    for (const element of pages) { element.replaceChildren(); element.style.width = `${lastWidth * zoom}px`; element.style.height = `${lastWidth * zoom * Number(element.dataset.ratio)}px` }
    void renderPage(currentPage)
    for (let number = Math.max(1, currentPage - 1); number <= Math.min(pages.length, currentPage + 1); number++) void renderPage(number)
    positionPage()
  }
  function setZoom(value: number) { zoom = Math.max(.5, Math.min(4, value)); zoomLabel.textContent = Math.round(zoom * 100) + '%'; remember(); invalidate() }
  function goTo(number: number) {
    if (!pdf || !Number.isFinite(number)) return
    savedSelection = null; currentPage = Math.max(1, Math.min(pdf.numPages, Math.round(number))); pageInput.value = String(currentPage); remember()
    positionPage()
    void renderPage(currentPage)
  }
  function positionPage() {
    positioning = true
    const sequence = ++scrollSequence
    requestAnimationFrame(() => {
      if (disposed || sequence !== scrollSequence) return
      scroller.scrollTop = pages[currentPage - 1]?.offsetTop ?? 0
      requestAnimationFrame(() => { if (sequence === scrollSequence) { positioning = false; if (!disposed) onScroll() } })
    })
  }
  function highlight(layer: HTMLElement, start: number, end: number) {
    const walker = document.createTreeWalker(layer, NodeFilter.SHOW_TEXT)
    let offset = 0, node: Node | null, first: [Node, number] | undefined, last: [Node, number] | undefined
    while ((node = walker.nextNode())) {
      const length = node.textContent?.length ?? 0
      if (!first && start <= offset + length) first = [node, Math.max(0, start - offset)]
      if (end <= offset + length) { last = [node, Math.max(0, end - offset)]; break }
      offset += length
    }
    if (first && last) { const range = document.createRange(); range.setStart(...first); range.setEnd(...last); const selected = window.getSelection(); selected?.removeAllRanges(); selected?.addRange(range) }
  }
  async function renderPage(number: number) {
    const doc = pdf, element = pages[number - 1], version = generation
    if (!doc || !element || disposed || rendered.has(number) || rendering.has(number)) return
    rendering.add(number)
    try {
      const page = await doc.getPage(number)
      if (disposed || version !== generation) return
      const base = page.getViewport({ scale: 1 })
      const scale = (lastWidth || Math.max(160, scroller.clientWidth - 24)) / base.width * zoom
      const viewport = page.getViewport({ scale })
      const ratio = Math.min(window.devicePixelRatio || 1, 2, Math.sqrt(6_000_000 / (viewport.width * viewport.height)))
      element.style.width = `${viewport.width}px`; element.style.height = `${viewport.height}px`; element.style.setProperty('--scale-factor', String(scale)); element.style.setProperty('--total-scale-factor', String(scale))
      const canvas = document.createElement('canvas'); canvas.setAttribute('aria-label', `pdf page ${number}`); canvas.width = Math.floor(viewport.width * ratio); canvas.height = Math.floor(viewport.height * ratio); canvas.style.width = '100%'; canvas.style.height = '100%'
      const item: { canvas: HTMLCanvasElement; task?: RenderTask; text?: TextLayer } = { canvas }; rendered.set(number, item); element.replaceChildren(canvas)
      item.task = page.render({ canvas, viewport, transform: ratio !== 1 ? [ratio, 0, 0, ratio, 0, 0] : undefined })
      await item.task.promise
      if (disposed || version !== generation) return
      const layer = document.createElement('div'); layer.className = 'textLayer'; element.append(layer)
      item.text = new TextLayer({ textContentSource: await page.getTextContent(), container: layer, viewport }); await item.text.render()
      if (disposed || version !== generation) return
      const query = searchInput.value.trim().toLocaleLowerCase()
      for (const span of item.text.textDivs) span.classList.toggle('attachment-match', !!query && (span.textContent ?? '').toLocaleLowerCase().includes(query))
      const destination = attachmentPosition(target.src)
      if (number === destination.page && destination.selection) highlight(layer, ...destination.selection)
      root.dataset.ready = 'true'; message('')
    } catch (error) {
      if (!disposed && version === generation && !(error instanceof Error && error.name === 'RenderingCancelledException')) { rendered.delete(number); message(attachmentMessage(error)); status.append(button('retry pdf page', 'retry', () => { void renderPage(number) })) }
    } finally { if (version === generation) rendering.delete(number) }
  }
  async function find() {
    const doc = pdf, version = ++searchGeneration, query = searchInput.value.trim().toLocaleLowerCase()
    matches = []; matchIndex = 0
    if (!doc || !query) { searchCount.textContent = ''; for (const span of root.querySelectorAll('.attachment-match')) span.classList.remove('attachment-match'); return }
    searchCount.textContent = 'searching…'
    for (let number = 1; number <= doc.numPages; number++) {
      try {
        const text = await (await doc.getPage(number)).getTextContent()
        if (disposed || version !== searchGeneration) return
        const value = text.items.map(item => 'str' in item ? item.str : '').join(' ')
        if (value.toLocaleLowerCase().includes(query)) matches.push({ page: number, text: value })
        if (number % 10 === 0) await new Promise(resolve => setTimeout(resolve, 0))
      } catch { if (version === searchGeneration) searchCount.textContent = 'search unavailable'; return }
    }
    if (version !== searchGeneration) return
    searchCount.textContent = matches.length ? `1 of ${matches.length} pages` : 'no matches'
    for (const item of rendered.values()) for (const span of item.text?.textDivs ?? []) span.classList.toggle('attachment-match', (span.textContent ?? '').toLocaleLowerCase().includes(query))
    if (matches.length) goTo(matches[0].page)
  }
  function jumpMatch(direction: number) { if (!matches.length) return; matchIndex = (matchIndex + direction + matches.length) % matches.length; searchCount.textContent = `${matchIndex + 1} of ${matches.length} pages`; goTo(matches[matchIndex].page) }
  async function start() {
    message('loading pdf…'); root.dataset.ready = 'false'
    try {
      resource = await acquireAttachment(target)
      if (disposed) { resource.release(); return }
      loading = loadPdf(resource.data?.bytes ?? resource.src)
      loading.onPassword = update => {
        message('this pdf needs a password.')
        const input = document.createElement('input'); input.type = 'password'; input.setAttribute('aria-label', 'pdf password')
        status.append(input, button('unlock pdf', 'unlock', () => update(input.value)))
      }
      pdf = await loading.promise
      if (disposed) { await loading.destroy(); return }
      count.textContent = `/ ${pdf.numPages}`; pageInput.max = String(pdf.numPages)
      const first = await pdf.getPage(1), viewport = first.getViewport({ scale: 1 })
      lastWidth = Math.max(160, scroller.clientWidth - 24)
      for (let number = 1; number <= pdf.numPages; number++) {
        const element = document.createElement('div'); element.className = 'attachment-page'; element.dataset.page = String(number); element.dataset.ratio = String(viewport.height / viewport.width)
        element.style.width = `${lastWidth * zoom}px`; element.style.height = `${lastWidth * zoom * viewport.height / viewport.width}px`
        pages.push(element); scroller.append(element); observer.observe(element)
      }
      const outline = await pdf.getOutline()
      type Outline = NonNullable<typeof outline>
      const addOutline = (items: Outline, depth = 0) => { for (const item of items) {
        const entry = button(item.title, item.title, () => { void (async () => { const dest = typeof item.dest === 'string' ? await pdf!.getDestination(item.dest) : item.dest; if (dest) { const page = typeof dest[0] === 'number' ? dest[0] : await pdf!.getPageIndex(dest[0]); goTo(page + 1); sidebar.hidden = true; resize() } })().catch(e => message(attachmentMessage(e))) }); entry.style.paddingLeft = `${12 + depth * 12}px`; sidebar.append(entry); addOutline(item.items, depth + 1)
      } }
      if (outline?.length) addOutline(outline); else sidebar.textContent = 'no outline in this pdf.'
      zoomLabel.textContent = Math.round(zoom * 100) + '%'; goTo(currentPage)
    } catch (error) { if (!disposed) { message(attachmentMessage(error)); status.append(button('retry pdf', 'retry', () => { void loading?.destroy().catch(() => {}); resource?.release(); resource = undefined; observer.disconnect(); pages.length = 0; rendered.clear(); rendering.clear(); scroller.replaceChildren(); sidebar.replaceChildren(); pdf = undefined; generation++; void start() })) } }
  }
  void start()
  return { dom: root, goTo, destroy() { disposed = true; generation++; searchGeneration++; observer.disconnect(); resizeObserver.disconnect(); for (const item of rendered.values()) { item.task?.cancel(); item.text?.cancel(); item.canvas.width = item.canvas.height = 0 } void loading?.destroy().catch(() => {}); resource?.release(); root.remove() } }
}
