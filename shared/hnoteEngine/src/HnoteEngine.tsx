import { useState } from 'react'
import { useHnote, useHnotePages } from './hooks/useHnotes'
import type { HnoteEngineProps } from './types'

// Desktop variant: strictly view-only. The iPad is the single writer (local-
// first SQLite, synced daily/manually); desktop renders the server mirror.
// No delete here — the next iPad push would just revive the row.
export function HnoteEngine({ hnoteId, renderLinkPicker }: HnoteEngineProps) {
  const { data: hnote } = useHnote(hnoteId)
  const { data: pages = [] } = useHnotePages(hnoteId)
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  const sortedPages = [...pages].sort((a, b) => a.position - b.position)

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <div className="flex items-center justify-between border-b border-neutral-800 px-4 py-2 shrink-0">
        <p className="text-sm text-neutral-300">{hnote?.title ?? 'Untitled'}</p>
        <div className="flex items-center gap-2">
          {renderLinkPicker && (
            <button
              onClick={() => setLinkPickerOpen(true)}
              className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
            >
              Link...
            </button>
          )}
        </div>
      </div>

      {linkPickerOpen && renderLinkPicker && (
        renderLinkPicker({ entityId: hnoteId, onClose: () => setLinkPickerOpen(false) })
      )}

      <div className="flex flex-1 flex-col items-center overflow-auto bg-neutral-950 p-6 gap-4">
        {sortedPages.length === 0 && (
          <div className="flex flex-col items-center gap-3 text-center m-auto">
            <span className="text-4xl">✏️</span>
            <p className="text-sm text-neutral-500">No drawing yet</p>
            <p className="text-xs text-neutral-600">Open this note on your iPad to add a drawing.</p>
          </div>
        )}
        {sortedPages.map((page) =>
          page.previewUrl ? (
            <img
              key={page.id}
              src={page.previewUrl}
              alt={`Page ${page.position + 1}`}
              className="max-w-full rounded-lg object-contain shadow-lg"
            />
          ) : (
            <div
              key={page.id}
              className="flex w-full max-w-2xl aspect-[8.5/11] items-center justify-center rounded-lg border border-neutral-800 bg-neutral-900"
            >
              <p className="text-xs text-neutral-600">Page {page.position + 1} — no preview yet</p>
            </div>
          ),
        )}
      </div>
    </div>
  )
}
