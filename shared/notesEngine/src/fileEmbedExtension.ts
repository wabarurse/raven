import { EditorView } from '@codemirror/view'
import type { Extension } from '@codemirror/state'

export type UploadedFile = {
  name: string
  mimeType: string
  url: string
  thumbnailUrl?: string | null
}

type Options = {
  upload: (file: globalThis.File) => Promise<UploadedFile>
}

export function isEmbeddable(file: Pick<globalThis.File, 'name' | 'type'>): boolean {
  const mime = file.type.toLowerCase()
  return mime.startsWith('image/') || mime === 'application/pdf' || /\.pdf$/i.test(file.name)
}

// `fileEmbedPreviewExtension` renders this: plain `![alt](src)` previews `src`
// directly; a PDF has no directly-renderable image, so it embeds the
// server-generated thumbnail as `src` and stashes the real file URL in the
// title (`"open:<url>"`), which the preview widget opens on click.
export function markdownFor(file: UploadedFile): string {
  if (file.mimeType === 'application/pdf' || /\.pdf$/i.test(file.name)) {
    // A local-first upload has no server-generated thumbnail until its first
    // push. Keep the PDF marker even in that state so the preview extension
    // can render the cached original immediately.
    return `![📄 ${file.name}](${file.thumbnailUrl ?? file.url} "open:${file.url}")`
  }
  return `![${file.name}](${file.url})`
}

/**
 * Pasting/dropping an image or PDF uploads it via `opts.upload` and inserts a
 * markdown reference at the drop/cursor position. A placeholder line (tagged with
 * a unique id comment) holds the spot during upload; on completion we look the
 * placeholder back up by exact text match and swap it for the final markdown.
 */
export function fileEmbedExtension(opts: Options): Extension {
  function embedFiles(view: EditorView, files: globalThis.File[], pos: number): void {
    let insertPos = pos
    for (const file of files) {
      const token = crypto.randomUUID()
      const placeholder = `<!--upload:${token}-->![Uploading ${file.name}…]()\n`

      view.dispatch({ changes: { from: insertPos, insert: placeholder } })
      insertPos += placeholder.length

      opts
        .upload(file)
        .then((uploaded) => {
          const replacement = `${markdownFor(uploaded)}\n`
          const doc = view.state.doc.toString()
          const idx = doc.indexOf(placeholder)
          if (idx === -1) return
          view.dispatch({ changes: { from: idx, to: idx + placeholder.length, insert: replacement } })
        })
        .catch(() => {
          const replacement = `![Upload failed: ${file.name}]()\n`
          const doc = view.state.doc.toString()
          const idx = doc.indexOf(placeholder)
          if (idx === -1) return
          view.dispatch({ changes: { from: idx, to: idx + placeholder.length, insert: replacement } })
        })
    }
  }

  return EditorView.domEventHandlers({
    paste(event, view) {
      const files = Array.from(event.clipboardData?.files ?? []).filter(isEmbeddable)
      if (files.length === 0) return false
      event.preventDefault()
      embedFiles(view, files, view.state.selection.main.from)
      return true
    },
    drop(event, view) {
      const files = Array.from(event.dataTransfer?.files ?? []).filter(isEmbeddable)
      if (files.length === 0) return false
      event.preventDefault()
      const pos = view.posAtCoords({ x: event.clientX, y: event.clientY }) ?? view.state.selection.main.from
      embedFiles(view, files, pos)
      return true
    },
  })
}
