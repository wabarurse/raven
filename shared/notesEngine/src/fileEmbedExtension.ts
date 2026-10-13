import { EditorView } from '@codemirror/view'
import type { Extension } from '@codemirror/state'
import { attachmentMarkdown } from './attachments'
import { attachmentKind } from './attachmentTypes'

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
  return attachmentKind(file.type, file.name) !== null
}

// Images and videos share the stable URL and size syntax. The video title
// keeps its type when metadata has not arrived yet; PDFs use an open: title.
export function markdownFor(file: UploadedFile): string {
  return attachmentMarkdown(file)
}

/**
 * Pasting/dropping an image, video or PDF uploads it via `opts.upload` and inserts a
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
        .catch((error: unknown) => {
          const reason = error instanceof Error ? `: ${error.message}` : ''
          const label = `Upload failed: ${file.name}${reason}`.replace(/[\[\]\r\n]/g, ' ')
          const replacement = `![${label}]()\n`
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
