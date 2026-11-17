import { syntaxTree } from '@codemirror/language'
import { RangeSetBuilder, StateField } from '@codemirror/state'
import type { EditorState, Text } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { parseEmbedAlt, withEmbedSize } from './embedSize'
import { cachedOriginalRel, resolveFileUrl } from './fileUrls'
import { openEmbedLightbox } from './imageLightbox'
import { getBlobs } from './local/adapter'
import type { FileAsset } from './types'
import { attachmentId, attachmentTarget } from './attachments'
import type { AttachmentTarget } from './attachments'
import { attachmentKind, type AttachmentKind } from './attachmentTypes'

// Image, video and PDF embeds follow Obsidian's live-preview strategy:
//  • a fresh embed renders at the full text width (height follows the aspect
//    ratio; PDFs get a default frame height);
//  • the display size lives in the markdown as `![alt|W](src)` / `|WxH`
//    (`embedSize.ts`), so a drag-resize is a document edit that autosaves,
//    syncs and survives reopening the note;
//  • when the cursor is on the embed's line the source text is revealed but the
//    rendered widget stays, as a block below the line, instead of vanishing;
//  • off the cursor's line an embed that is alone on its line replaces the WHOLE
//    line as a block widget (like transclusions in `noteEmbeds.ts`), so the
//    source collapses onto the embed and leaves no empty line box or widget
//    buffer around it. An embed sharing its line with text stays inline;
//  • clicking an image (or the ⤢ button on any embed) opens a zoomable preview
//    (`imageLightbox.ts`) and never moves the cursor into the link.

type FileEmbedMatch = {
  from: number
  to: number
  /** Raw alt text, size suffix included. */
  alt: string
  /** Alt text without the size suffix — what the caption shows. */
  label: string
  width: number | null
  height: number | null
  src: string
  openUrl: string | null
  kind: AttachmentKind
}

const FILE_EMBED_REGEX = /!\[([^\]]*)\]\((\S+?)(?:\s+"([^"]*)")?\)/g

export const MIN_EMBED_PX = 80
const DEFAULT_PDF_HEIGHT = 600

function isInsideCodeNode(from: number, to: number, state: EditorState): boolean {
  let inside = false
  syntaxTree(state).iterate({
    from,
    to,
    enter(node) {
      if (node.name.includes('Code') || node.name.includes('Fenced')) inside = true
    },
  })
  return inside
}

function findFileEmbeds(doc: Text, state: EditorState, files: readonly FileAsset[] = []): FileEmbedMatch[] {
  const text = doc.toString()
  const matches: FileEmbedMatch[] = []
  FILE_EMBED_REGEX.lastIndex = 0
  let match: RegExpExecArray | null
  while ((match = FILE_EMBED_REGEX.exec(text)) !== null) {
    const from = match.index
    const to = match.index + match[0].length
    if (isInsideCodeNode(from, to, state)) continue
    const title = match[3]
    const { label, width, height } = parseEmbedAlt(match[1])
    const file = files.find(file => file.id === attachmentId(match![2]))
    const kind = title?.startsWith('open:') ? 'pdf' : (file ? attachmentKind(file.mimeType, file.name) : null)
      ?? (title === 'video' ? 'video' : attachmentKind('', label) ?? attachmentKind('', match[2]))
    matches.push({
      kind: kind ?? 'image',
      from,
      to,
      alt: match[1],
      label,
      width,
      height,
      src: match[2],
      openUrl: title?.startsWith('open:') ? title.slice('open:'.length) : kind === 'pdf' ? match[2] : null,
    })
  }
  for (const wiki of text.matchAll(/!\[\[(file:[^\]|]+)(?:\|([^\]]*))?\]\]/g)) {
    const from = wiki.index!, to = from + wiki[0].length
    if (isInsideCodeNode(from, to, state)) continue
    const file = files.find(file => file.id === attachmentId(wiki[1]))
    const { label, width, height } = parseEmbedAlt(wiki[2] ?? file?.name ?? 'attachment')
    const target = file ? attachmentTarget(file, wiki[1].includes('#') ? '#' + wiki[1].split('#')[1] : '') : null
    matches.push({ kind: target?.kind ?? attachmentKind('', label) ?? 'image', from, to, alt: wiki[2] ?? label, label, width, height, src: target?.src ?? wiki[1], openUrl: target?.kind === 'pdf' ? target.src : null })
  }
  return matches.sort((a, b) => a.from - b.from)
}

/** Largest width an embed can take: the editor's text column. 0 when unknown (no layout). */
function textWidth(view: EditorView): number {
  const content = view.contentDOM
  const rect = content.getBoundingClientRect()
  if (rect.width <= 0) return 0
  const cs = getComputedStyle(content)
  return Math.max(0, rect.width - (parseFloat(cs.paddingLeft) || 0) - (parseFloat(cs.paddingRight) || 0))
}

/** The embed this widget DOM currently stands for (positions may have shifted since it was built). */
function matchAtWidget(view: EditorView, cache: StateField<FileEmbedMatch[]>, dom: HTMLElement): FileEmbedMatch | null {
  const pos = view.posAtDOM(dom)
  const line = view.state.doc.lineAt(pos)
  const onLine = view.state.field(cache).filter((m) => m.from >= line.from && m.to <= line.to)
  if (onLine.length === 0) return null
  return (
    onLine.find((m) => m.from <= pos && pos <= m.to) ??
    [...onLine].reverse().find((m) => m.from <= pos) ??
    onLine[0]
  )
}

type ResizeOptions = {
  /** Images and videos keep their aspect ratio: only the width is written. PDFs persist both. */
  keepAspect: boolean
  cache: StateField<FileEmbedMatch[]>
}

function addResizeHandle(view: EditorView, wrapper: HTMLElement, inner: HTMLElement, opts: ResizeOptions): void {
  if (view.state.readOnly) return
  const handle = document.createElement('div')
  handle.className = 'cm-file-embed-resize'
  handle.title = 'drag to resize'
  handle.style.cssText =
    `position:absolute;bottom:4px;right:4px;width:12px;height:12px;z-index:10;opacity:0.8;` +
    `cursor:nwse-resize;touch-action:none;` +
    `border-right:2px solid #737373;border-bottom:2px solid #737373;border-radius:0 0 2px 0;`

  handle.addEventListener('pointerdown', (e) => {
    if (e.button !== 0) return
    e.preventDefault()
    e.stopPropagation()

    const startX = e.clientX
    const startY = e.clientY
    const startW = wrapper.getBoundingClientRect().width || parseFloat(wrapper.style.width) || 0
    const startH = inner.getBoundingClientRect().height || parseFloat(inner.style.height) || 0
    const maxW = textWidth(view)
    let newW = startW
    let newH = startH

    // Overlay to capture mouse events that would otherwise be swallowed by iframes.
    const shield = document.createElement('div')
    shield.style.cssText = `position:fixed;top:0;left:0;right:0;bottom:0;z-index:9999;cursor:nwse-resize;`
    document.body.appendChild(shield)

    const onMove = (ev: MouseEvent) => {
      newW = Math.max(MIN_EMBED_PX, startW + (ev.clientX - startX))
      if (maxW > 0) newW = Math.min(newW, maxW)
      wrapper.style.width = `${Math.round(newW)}px`
      if (!opts.keepAspect) {
        newH = Math.max(MIN_EMBED_PX, startH + (ev.clientY - startY))
        inner.style.height = `${Math.round(newH)}px`
      }
    }

    const onUp = () => {
      document.removeEventListener('pointermove', onMove)
      document.removeEventListener('pointerup', onUp)
      document.removeEventListener('pointercancel', onCancel)
      shield.remove()
      if (!wrapper.isConnected) return

      // Persist the size into the markdown (`![alt|W](…)`), Obsidian-style.
      const match = matchAtWidget(view, opts.cache, wrapper)
      if (!match) return
      const before = view.state.sliceDoc(match.from, match.to)
      const after = withEmbedSize(before, opts.keepAspect ? { width: newW } : { width: newW, height: newH })
      if (after === before) return
      view.dispatch({ changes: { from: match.from, to: match.to, insert: after } })
    }

    const onCancel = () => {
      document.removeEventListener('pointermove', onMove)
      document.removeEventListener('pointerup', onUp)
      document.removeEventListener('pointercancel', onCancel)
      shield.remove()
      wrapper.style.width = `${Math.round(startW)}px`
      if (!opts.keepAspect) inner.style.height = `${Math.round(startH)}px`
    }
    document.addEventListener('pointercancel', onCancel)
    document.addEventListener('pointermove', onMove)
    document.addEventListener('pointerup', onUp)
  })

  wrapper.appendChild(handle)
}

function addOpenButton(wrapper: HTMLElement, onOpen: () => void): void {
  const button = document.createElement('button')
  button.type = 'button'
  button.className = 'cm-file-embed-open'
  button.title = 'open preview'
  button.setAttribute('aria-label', 'open preview')
  button.textContent = '⤢'
  button.style.cssText =
    'position:absolute;top:6px;right:6px;z-index:10;width:26px;height:26px;border-radius:6px;' +
    'border:1px solid #3f3f3f;background:rgba(23,23,23,0.85);color:#d4d4d4;font-size:14px;' +
    'line-height:1;cursor:pointer;opacity:0.75;'
  // WebKit puts video volume controls in the top corners; keep our expand
  // button in the caption so it never covers a native playback control.
  if (wrapper.dataset.embedKind === 'video') {
    button.style.top = 'auto'; button.style.bottom = '2px'; button.style.right = '24px'
    button.style.width = button.style.height = '22px'
  }
  button.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()
  })
  button.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    onOpen()
  })
  wrapper.appendChild(button)
}

/**
 * Resolve a stable PDF URL to the on-device blob when it is cached. Newly
 * dropped files are written there before this widget is created, while files
 * missing locally still fall back to the server proxy.
 */
function setPdfSource(iframe: HTMLIFrameElement, url: string, label: string): void {
  const rel = cachedOriginalRel(url, label)
  if (!rel) {
    iframe.src = url
    return
  }

  try {
    const blobs = getBlobs()
    void blobs.has(rel).then(
      (cached) => {
        iframe.src = cached ? blobs.localUri(rel) : url
      },
      () => {
        iframe.src = url
      },
    )
  } catch {
    // The extension can be constructed before platform sync bootstrap in
    // isolated previews/tests; the stable proxy remains a valid fallback.
    iframe.src = url
  }
}

export type EmbedRenderer = (target: AttachmentTarget) => { dom: HTMLElement; open: () => void; destroy: () => void }
export function fileEmbedPreviewExtension(baseUrl: string, options: { resolve?: (url: string) => string; render?: EmbedRenderer; files?: readonly FileAsset[] } = {}) {
  // Notes may have absolute URLs (MinIO presigned, or a proxy URL from a
  // different environment such as http://localhost:8080/api/files/...) baked
  // into their markdown at upload time. `resolveFileUrl` rewrites both kinds to
  // the current API base so embeds work regardless of where they were created.
  const resolve = (url: string): string => options.resolve?.(url) ?? resolveFileUrl(url, baseUrl)

  const fileEmbedCache = StateField.define<FileEmbedMatch[]>({
    create(state) {
      return findFileEmbeds(state.doc, state, options.files)
    },
    update(matches, tr) {
      if (!tr.docChanged) return matches
      return findFileEmbeds(tr.state.doc, tr.state, options.files)
    },
  })

  class FileEmbedWidget extends WidgetType {
    private cleanup?: () => void
    constructor(
      readonly match: FileEmbedMatch,
      /** True when rendered as a block widget: under the active line (source visible) or in place of a whole line. */
      readonly block: boolean,
    ) {
      super()
    }

    toDOM(view: EditorView): HTMLElement {
      const wrapper = this.build(view)
      if (!this.block) return wrapper
      // CodeMirror measures block widgets by their border box, so a margin would
      // drift the height map: the 4px breathing room is padding on a holder.
      wrapper.style.margin = '0'
      const holder = document.createElement('div')
      holder.className = 'cm-file-embed-block'
      holder.style.cssText = 'padding:4px 0;'
      holder.append(wrapper)
      return holder
    }

    private build(view: EditorView): HTMLElement {
      const wrapper = document.createElement('div')
      wrapper.className = 'cm-file-embed'
      wrapper.dataset.embedKind = this.match.kind
      wrapper.style.cssText =
        'display:block;position:relative;margin:4px 0;border-radius:8px;overflow:hidden;' +
        'background:#171717;border:1px solid #262626;box-sizing:border-box;max-width:100%;'
      // Text width by default; an Obsidian `|W` suffix pins the width.
      wrapper.style.width = this.match.width ? `${this.match.width}px` : '100%'

      if (options.render) {
        const rendered = options.render({ kind: this.match.kind, src: resolve(this.match.openUrl ?? this.match.src), label: this.match.label.replace(/^📄\s*/, '') })
        this.cleanup = rendered.destroy
        if (this.match.openUrl) rendered.dom.style.height = `${this.match.height ?? DEFAULT_PDF_HEIGHT}px`
        wrapper.append(rendered.dom)
        this._caption(wrapper)
        if (!this.match.openUrl) addOpenButton(wrapper, rendered.open)
        addResizeHandle(view, wrapper, rendered.dom, { keepAspect: !this.match.openUrl, cache: fileEmbedCache })
      } else if (this.match.openUrl) this._buildPdfEmbed(view, wrapper, resolve(this.match.openUrl))
      else this._buildMediaEmbed(view, wrapper, resolve(this.match.src))
      return wrapper
    }
    destroy(): void { this.cleanup?.() }

    private _caption(wrapper: HTMLElement): void {
      if (!this.match.label && this.match.kind !== 'video') return
      const caption = document.createElement('div')
      caption.className = 'cm-file-embed-caption'
      caption.textContent = this.match.label || 'video'
      caption.style.cssText = 'font-size:12px;color:#a3a3a3;padding:4px 8px;border-top:1px solid #262626;'
      if (this.match.kind === 'video') { caption.style.paddingRight = '56px'; caption.style.minHeight = '28px'; caption.style.boxSizing = 'border-box' }
      wrapper.appendChild(caption)
    }

    private _buildPdfEmbed(view: EditorView, wrapper: HTMLElement, pdfUrl: string): void {
      const label = this.match.label
      const iframe = document.createElement('iframe')
      iframe.className = 'cm-file-embed-frame'
      iframe.title = label || 'pdf'
      setPdfSource(iframe, pdfUrl, label)
      iframe.style.cssText = 'display:block;width:100%;border:none;'
      iframe.style.height = `${this.match.height ?? DEFAULT_PDF_HEIGHT}px`
      iframe.addEventListener('mousedown', (e) => e.stopPropagation())
      wrapper.appendChild(iframe)

      this._caption(wrapper)
      addOpenButton(wrapper, () => openEmbedLightbox({ kind: 'pdf', src: pdfUrl, label }))
      addResizeHandle(view, wrapper, iframe, { keepAspect: false, cache: fileEmbedCache })
    }

    private _buildMediaEmbed(view: EditorView, wrapper: HTMLElement, src: string): void {
      const label = this.match.label
      const video = this.match.kind === 'video'
      const img = video ? document.createElement('video') : document.createElement('img')
      img.className = video ? 'cm-file-embed-video' : 'cm-file-embed-img'
      if (img instanceof HTMLVideoElement) { img.controls = true; img.playsInline = true; img.preload = 'metadata'; this.cleanup = () => { img.pause(); img.removeAttribute('src'); img.load() } }
      img.src = src
      if (img instanceof HTMLImageElement) img.alt = label
      else img.setAttribute('aria-label', label || 'video')
      img.draggable = false
      img.style.cssText = 'display:block;width:100%;height:auto;object-fit:contain;'
      if (!video) img.style.cursor = 'zoom-in'
      if (this.match.height) img.style.height = `${this.match.height}px`
      img.onerror = () => {
        wrapper.textContent = `❌ Failed to load: ${label || src}`
      }
      // A click previews the image; it must not place the cursor in the link.
      img.addEventListener('mousedown', (e) => {
        if (video || (e as MouseEvent).button !== 0) return
        e.preventDefault()
        e.stopPropagation()
      })
      img.addEventListener('click', (e) => {
        if (video) return
        e.preventDefault()
        e.stopPropagation()
        openEmbedLightbox({ kind: 'image', src, label })
      })
      wrapper.appendChild(img)

      this._caption(wrapper)
      addOpenButton(wrapper, () => { if (img instanceof HTMLVideoElement) img.pause(); openEmbedLightbox({ kind: video ? 'video' : 'image', src, label }) })
      addResizeHandle(view, wrapper, img, { keepAspect: true, cache: fileEmbedCache })
    }

    get estimatedHeight(): number {
      return this.match.openUrl ? (this.match.height ?? DEFAULT_PDF_HEIGHT) : (this.match.height ?? -1)
    }

    eq(other: FileEmbedWidget): boolean {
      return (
        this.match.kind === other.match.kind &&
        this.match.src === other.match.src &&
        this.match.alt === other.match.alt &&
        this.match.openUrl === other.match.openUrl &&
        this.block === other.block
      )
    }

    ignoreEvent(event: Event): boolean {
      // The caption is the one part that behaves like text (click = edit the
      // source); everything else is handled by the widget itself.
      const target = event.target as HTMLElement | null
      return !target?.closest?.('.cm-file-embed-caption')
    }
  }

  const fileEmbedDecorations = EditorView.decorations.compute(
    [fileEmbedCache, 'selection'],
    (state) => {
      const doc = state.doc
      const cursorLine = doc.lineAt(state.selection.main.head).number
      const matches = state.field(fileEmbedCache)
      const builder = new RangeSetBuilder<Decoration>()
      for (const match of matches) {
        const line = doc.lineAt(match.from)
        if (!state.readOnly && line.number === cursorLine) {
          // Active line: reveal the source, keep the rendered embed underneath.
          builder.add(
            line.to,
            line.to,
            Decoration.widget({ widget: new FileEmbedWidget(match, true), side: 1, block: true }),
          )
        } else if (match.to <= line.to && !doc.sliceString(line.from, match.from).trim() && !doc.sliceString(match.to, line.to).trim()) {
          // Alone on its line (and not spilling onto the next one, as a multi-line alt can): the whole line collapses onto the embed.
          builder.add(line.from, line.to, Decoration.replace({ widget: new FileEmbedWidget(match, true), block: true }))
        } else {
          builder.add(match.from, match.to, Decoration.replace({ widget: new FileEmbedWidget(match, false) }))
        }
      }
      return builder.finish()
    },
  )

  return [fileEmbedCache, fileEmbedDecorations]
}
