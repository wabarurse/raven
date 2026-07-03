import { useHnotes } from '@hnote-engine'
import { EntityListItem } from '../../components/EntityListItem'
import { formatDate } from '../../lib/format'
import type { Hnote } from '@hnote-engine'

type Props = {
  selectedHnoteId: string | undefined
  onSelect: (id: string) => void
}

// View-only: hnotes are local-first on the iPad (the single writer) and
// mirrored here via its daily/manual sync. A desktop delete would only be
// revived by the next push, so no write affordances exist on this side.
export function HnotesList({ selectedHnoteId, onSelect }: Props) {
  const { data: hnotes = [] } = useHnotes()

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
          />
        ))}
      </div>
    </div>
  )
}
