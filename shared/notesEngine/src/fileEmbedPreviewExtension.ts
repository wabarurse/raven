import { syntaxTree } from '@codemirror/language'
import { RangeSetBuilder, StateField } from '@codemirror/state'
import type { EditorState, Text } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { cachedOriginalRel, resolveFileUrl } from './fileUrls'
import { getBlobs } from './local/adapter'

type FileEmbedMatch = {
  from: number
  to: number
  alt: string
  src: string
  openUrl: string | null
}

const FILE_EMBED_REGEX = /!\[([^\]]*)\]\((\S+?)(?:\s+"([^"]*)")?\)/g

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

function findFileEmbeds(doc: Text, state: EditorState): FileEmbedMatch[] {
  const text = doc.toString()
  const matches: FileEmbedMatch[] = []
  FILE_EMBED_REGEX.lastIndex = 0
  let match: RegExpExecArray | null
  while ((match = FILE_EMBED_REGEX.exec(text)) !== null) {
    const from = match.index
    const to = match.index + match[0].length
    if (isInsideCodeNode(from, to, state)) continue
    const title = match[3]
    matches.push({
      from,
      to,
      alt: match[1],
      src: match[2],
      openUrl: title?.startsWith('open:') ? title.slice('open:'.length) : null,
    })
  }
  return matches
}

function addResizeHandle(wrapper: HTMLElement, innerEl: HTMLElement): void {
  wrapper.style.position = 'relative'

  const handle = document.createElement('div')
  handle.title = 'Drag to resize'
  handle.style.cssText =
    `position:absolute;bottom:4px;right:4px;width:10px;height:10px;z-index:10;opacity:0.7;` +
    `cursor:nwse-resize;` +
    `border-right:2px solid #555;border-bottom:2px solid #555;border-radius:0 0 2px 0;`

  handle.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()

    const startX = e.clientX
    const startY = e.clientY
    const startH = innerEl.offsetHeight
    const startW = wrapper.offsetWidth

    // Overlay to capture mouse events that would otherwise be swallowed by iframes.
    const shield = document.createElement('div')
    shield.style.cssText = `position:fixed;top:0;left:0;right:0;bottom:0;z-index:9999;cursor:nwse-resize;`
    document.body.appendChild(shield)

    const onMove = (ev: MouseEvent) => {
      const newH = Math.max(80, startH + (ev.clientY - startY))
      const newW = Math.max(80, startW + (ev.clientX - startX))
      innerEl.style.height = `${newH}px`
      wrapper.style.width = `${newW}px`
      innerEl.style.width = '100%'
      innerEl.style.maxWidth = ''
      innerEl.style.maxHeight = ''
    }

    const onUp = () => {
      document.removeEventListener('mousemove', onMove)
      document.removeEventListener('mouseup', onUp)
      shield.remove()
    }

    document.addEventListener('mousemove', onMove)
    document.addEventListener('mouseup', onUp)
  })

  wrapper.appendChild(handle)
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

export function fileEmbedPreviewExtension(baseUrl: string) {
  // Notes may have absolute URLs (MinIO presigned, or a proxy URL from a
  // different environment such as http://localhost:8080/api/files/...) baked
  // into their markdown at upload time. `resolveFileUrl` rewrites both kinds to
  // the current API base so embeds work regardless of where they were created.
  const resolve = (url: string): string => resolveFileUrl(url, baseUrl)

  class FileEmbedWidget extends WidgetType {
    constructor(readonly match: FileEmbedMatch) {
      super()
    }

    toDOM(): HTMLElement {
      if (this.match.openUrl) {
        return this._buildPdfEmbed(resolve(this.match.openUrl), this.match.alt)
      }
      return this._buildImageEmbed(resolve(this.match.src), this.match.alt)
    }

    private _buildPdfEmbed(pdfUrl: string, label: string): HTMLElement {
      const wrapper = document.createElement('div')
      wrapper.style.cssText =
        'display:block;width:100%;margin:6px 0;border-radius:8px;overflow:hidden;' +
        'background:#171717;border:1px solid #262626;box-sizing:border-box;'

      const iframe = document.createElement('iframe')
      setPdfSource(iframe, pdfUrl, label)
      iframe.style.cssText = 'display:block;width:100%;height:600px;border:none;'
      iframe.addEventListener('mousedown', (e) => e.stopPropagation())
      wrapper.appendChild(iframe)

      if (label) {
        const caption = document.createElement('div')
        caption.textContent = label
        caption.style.cssText =
          'font-size:12px;color:#a3a3a3;padding:4px 8px;border-top:1px solid #262626;'
        wrapper.appendChild(caption)
      }

      addResizeHandle(wrapper, iframe)
      return wrapper
    }

    private _buildImageEmbed(src: string, alt: string): HTMLElement {
      const wrapper = document.createElement('div')
      wrapper.style.cssText =
        'display:inline-block;width:320px;margin:2px 0;border-radius:8px;overflow:hidden;' +
        'background:#171717;border:1px solid #262626;vertical-align:top;box-sizing:border-box;'

      const img = document.createElement('img')
      img.src = src
      img.alt = alt
      img.draggable = false
      img.style.cssText = 'display:block;width:100%;height:240px;object-fit:contain;'
      img.onerror = () => {
        wrapper.textContent = `❌ Failed to load: ${alt || src}`
      }
      wrapper.appendChild(img)

      if (alt) {
        const caption = document.createElement('div')
        caption.textContent = alt
        caption.style.cssText = 'font-size:12px;color:#a3a3a3;padding:4px 8px;'
        wrapper.appendChild(caption)
      }

      addResizeHandle(wrapper, img)
      return wrapper
    }

    eq(other: FileEmbedWidget): boolean {
      return (
        this.match.src === other.match.src &&
        this.match.alt === other.match.alt &&
        this.match.openUrl === other.match.openUrl &&
        this.match.from === other.match.from
      )
    }

    ignoreEvent(): boolean {
      return false
    }
  }

  const fileEmbedCache = StateField.define<FileEmbedMatch[]>({
    create(state) {
      return findFileEmbeds(state.doc, state)
    },
    update(matches, tr) {
      if (!tr.docChanged) return matches
      return findFileEmbeds(tr.state.doc, tr.state)
    },
  })

  const fileEmbedDecorations = EditorView.decorations.compute(
    [fileEmbedCache, 'selection'],
    (state) => {
      const doc = state.doc
      const cursorLine = doc.lineAt(state.selection.main.head).number
      const matches = state.field(fileEmbedCache)
      const builder = new RangeSetBuilder<Decoration>()
      for (const match of matches) {
        if (doc.lineAt(match.from).number === cursorLine) continue
        builder.add(match.from, match.to, Decoration.replace({ widget: new FileEmbedWidget(match) }))
      }
      return builder.finish()
    },
  )

  return [fileEmbedCache, fileEmbedDecorations]
}
