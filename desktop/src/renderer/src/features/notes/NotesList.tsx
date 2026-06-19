import { useNotes, useCreateNote, useUpdateNote, useDeleteNote } from '../../hooks/useNotes'
import { EntityListItem } from '../../components/EntityListItem'
import { formatDate } from '../../lib/format'
import type { Note } from '../../lib/api/types'

type Props = {
  selectedNoteId: string | undefined
  onSelect: (id: string) => void
}

function excerpt(content: string) {
  const first = content.split('\n').find((l) => l.trim()) ?? ''
  return first.replace(/^#+\s*/, '').slice(0, 60) || 'Empty note'
}

export function NotesList({ selectedNoteId, onSelect }: Props) {
  const { data: notes = [] } = useNotes()
  const createNote = useCreateNote()
  const updateNote = useUpdateNote()
  const deleteNote = useDeleteNote()

  function handleCreate() {
    createNote.mutate({ content: '' }, { onSuccess: (note: Note) => onSelect(note.id) })
  }

  return (
    <div
      className="flex h-full flex-col border-r border-neutral-800 bg-neutral-950"
      style={{ width: 'var(--list-width)', flexShrink: 0 }}
    >
      <div className="flex items-center justify-between border-b border-neutral-800 px-3 py-3">
        <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
          Notes
        </span>
        <button
          onClick={handleCreate}
          disabled={createNote.isPending}
          className="rounded-md bg-neutral-800 px-2 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors disabled:opacity-50"
        >
          + New
        </button>
      </div>

      <div className="flex-1 overflow-y-auto">
        {notes.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">No notes yet</p>
        )}
        {notes.map((note) => (
          <EntityListItem
            key={note.id}
            title={excerpt(note.content)}
            subtitle={formatDate(note.updatedAt)}
            selected={selectedNoteId === note.id}
            onSelect={() => onSelect(note.id)}
            actions={
              <>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    updateNote.mutate({ id: note.id, body: { is_pinned: !note.isPinned } })
                  }}
                  title={note.isPinned ? 'Unpin' : 'Pin'}
                  className="rounded p-0.5 text-neutral-500 hover:text-yellow-400 transition-colors"
                >
                  {note.isPinned ? '📌' : '🖈'}
                </button>
                <button
                  onClick={(e) => {
                    e.stopPropagation()
                    deleteNote.mutate(note.id)
                  }}
                  title="Delete"
                  className="rounded p-0.5 text-neutral-500 hover:text-red-400 transition-colors"
                >
                  ×
                </button>
              </>
            }
          />
        ))}
      </div>
    </div>
  )
}
