import { useHnotes } from '../../hooks/useHnotes'
import type { Hnote } from '../../lib/api/types'

type Props = {
  categoryId: string | undefined
  selectedHnoteId: string | undefined
  onSelect: (id: string) => void
}

function HnoteCard({ hnote, selected, onSelect }: { hnote: Hnote; selected: boolean; onSelect: () => void }) {
  return (
    <button
      onClick={onSelect}
      className={`group relative flex flex-col overflow-hidden rounded-lg border transition-colors ${
        selected
          ? 'border-neutral-500 bg-neutral-800'
          : 'border-neutral-800 bg-neutral-900 hover:border-neutral-700'
      }`}
    >
      {/* Preview image or placeholder */}
      <div className="aspect-[4/3] w-full overflow-hidden bg-neutral-800">
        {hnote.previewUrl ? (
          <img
            src={hnote.previewUrl}
            alt={hnote.title ?? 'Handwritten note'}
            className="h-full w-full object-cover"
            loading="lazy"
          />
        ) : (
          <div className="flex h-full items-center justify-center">
            <span className="text-2xl text-neutral-600">✏️</span>
          </div>
        )}
      </div>

      {/* Title */}
      <div className="px-2 py-1.5">
        <p className="truncate text-xs text-neutral-300">{hnote.title ?? 'Untitled'}</p>
      </div>
    </button>
  )
}

export function HnotesList({ categoryId, selectedHnoteId, onSelect }: Props) {
  const { data: hnotes = [] } = useHnotes(categoryId)

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <div className="border-b border-neutral-800 px-4 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Handwritten Notes
        </span>
      </div>

      <div className="flex-1 overflow-y-auto p-4">
        {hnotes.length === 0 ? (
          <p className="py-8 text-center text-xs text-neutral-600">
            No handwritten notes yet. Create one on your iPad.
          </p>
        ) : (
          <div className="grid grid-cols-3 gap-3 xl:grid-cols-4">
            {hnotes.map((h) => (
              <HnoteCard
                key={h.id}
                hnote={h}
                selected={selectedHnoteId === h.id}
                onSelect={() => onSelect(h.id)}
              />
            ))}
          </div>
        )}
      </div>
    </div>
  )
}
