import { useState } from 'react'
import { useDeleteHnote } from '../../hooks/useHnotes'
import { LinkPicker } from '../../components/LinkPicker'
import type { Hnote } from '../../lib/api/types'

type Props = {
  hnote: Hnote
  onDeleted: () => void
}

export function HnoteViewer({ hnote, onDeleted }: Props) {
  const deleteHnote = useDeleteHnote()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function handleDelete() {
    if (!window.confirm('Delete this handwritten note? This cannot be undone.')) return
    deleteHnote.mutate(hnote.id, { onSuccess: onDeleted })
  }

  return (
    <div className="flex h-full flex-col overflow-hidden">
      {/* Toolbar */}
      <div className="flex items-center justify-between border-b border-neutral-800 px-4 py-2 shrink-0">
        <p className="text-sm text-neutral-300">{hnote.title ?? 'Untitled'}</p>
        <div className="flex items-center gap-2">
          <button
            onClick={() => setLinkPickerOpen(true)}
            className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
          >
            Link...
          </button>
          <button
            onClick={handleDelete}
            disabled={deleteHnote.isPending}
            className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-red-400 hover:bg-red-900/30 transition-colors disabled:opacity-50"
          >
            Delete
          </button>
        </div>
      </div>
      {linkPickerOpen && (
        <LinkPicker entityType="hnote" entityId={hnote.id} onClose={() => setLinkPickerOpen(false)} />
      )}

      {/* Preview */}
      <div className="flex flex-1 items-center justify-center overflow-auto bg-neutral-950 p-6">
        {hnote.previewUrl ? (
          <img
            src={hnote.previewUrl}
            alt={hnote.title ?? 'Handwritten note'}
            className="max-h-full max-w-full rounded-lg object-contain shadow-lg"
          />
        ) : (
          <div className="flex flex-col items-center gap-3 text-center">
            <span className="text-4xl">✏️</span>
            <p className="text-sm text-neutral-500">No drawing yet</p>
            <p className="text-xs text-neutral-600">
              Open this note on your iPad to add a drawing.
            </p>
          </div>
        )}
      </div>
    </div>
  )
}
