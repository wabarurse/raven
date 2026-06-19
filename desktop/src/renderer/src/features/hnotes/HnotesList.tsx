import { useHnotes, useDeleteHnote } from '../../hooks/useHnotes'
import type { Hnote } from '../../lib/api/types'

type Props = {
  selectedHnoteId: string | undefined
  onSelect: (id: string) => void
}

function formatDate(iso: string) {
  return new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
}

export function HnotesList({ selectedHnoteId, onSelect }: Props) {
  const { data: hnotes = [] } = useHnotes()
  const deleteHnote = useDeleteHnote()

  return (
    <div
      className="flex h-full flex-col border-r border-neutral-800 bg-neutral-950"
      style={{ width: 'var(--list-width)', flexShrink: 0 }}
    >
      <div className="border-b border-neutral-800 px-3 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Handwritten Notes
        </span>
      </div>

      <div className="flex-1 overflow-y-auto">
        {hnotes.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">
            No handwritten notes yet. Create one on your iPad.
          </p>
        )}
        {hnotes.map((hnote: Hnote) => (
          <div
            key={hnote.id}
            onClick={() => onSelect(hnote.id)}
            className={`group relative cursor-pointer border-b border-neutral-800/50 px-3 py-2.5 transition-colors ${
              selectedHnoteId === hnote.id ? 'bg-neutral-800' : 'hover:bg-neutral-900'
            }`}
          >
            <p className="truncate text-sm text-neutral-200">{hnote.title ?? 'Untitled'}</p>
            <p className="mt-0.5 text-xs text-neutral-600">{formatDate(hnote.updatedAt)}</p>

            <div className="absolute right-2 top-2 hidden items-center gap-1 group-hover:flex">
              <button
                onClick={(e) => {
                  e.stopPropagation()
                  deleteHnote.mutate(hnote.id)
                }}
                title="Delete"
                className="rounded p-0.5 text-neutral-500 hover:text-red-400 transition-colors"
              >
                ×
              </button>
            </div>
          </div>
        ))}
      </div>
    </div>
  )
}
