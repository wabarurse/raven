import { useHnotes, useDeleteHnote } from '../../hooks/useHnotes'
import { EntityListItem } from '../../components/EntityListItem'
import { formatDate } from '../../lib/format'
import type { Hnote } from '../../lib/api/types'

type Props = {
  selectedHnoteId: string | undefined
  onSelect: (id: string) => void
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
          <EntityListItem
            key={hnote.id}
            title={hnote.title ?? 'Untitled'}
            subtitle={formatDate(hnote.updatedAt)}
            selected={selectedHnoteId === hnote.id}
            onSelect={() => onSelect(hnote.id)}
            actions={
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
            }
          />
        ))}
      </div>
    </div>
  )
}
