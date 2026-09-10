import { useState } from 'react'
import { Pin, MoreHorizontal, Trash2, RotateCcw, ArrowLeft } from 'lucide-react'
import {
  useNotes,
  useCreateNote,
  useUpdateNote,
  useDeleteNote,
  useTrashedNotes,
  useRestoreNote,
  useHardDeleteNote,
} from '../../hooks/useNotes'
import { noteLabel } from '../../components/legacyWikiLinks'
import { EntityListItem } from '../../components/EntityListItem'
import {
  DropdownMenu,
  DropdownMenuTrigger,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
} from '../../components/ui/dropdown-menu'
import { formatDate } from '../../lib/format'
import type { Note } from '../../lib/api/types'

type Props = {
  selectedNoteId: string | undefined
  onSelect: (id: string) => void
}

function excerpt(content: string) {
  const first = noteLabel(content)
  return first.replace(/^#+\s*/, '').slice(0, 60) || 'Empty note'
}

export function NotesList({ selectedNoteId, onSelect }: Props) {
  const [showTrash, setShowTrash] = useState(false)
  const { data: notes = [] } = useNotes()
  const { data: trashed = [] } = useTrashedNotes()
  const createNote = useCreateNote()
  const updateNote = useUpdateNote()
  const deleteNote = useDeleteNote()
  const restoreNote = useRestoreNote()
  const hardDeleteNote = useHardDeleteNote()

  function handleCreate() {
    createNote.mutate({ content: '' }, { onSuccess: (note: Note) => onSelect(note.id) })
  }

  if (showTrash) {
    return (
      <div className="flex h-full w-full flex-col">
        <div className="flex items-center gap-2 border-b border-neutral-800 px-3 py-3">
          <button
            onClick={() => setShowTrash(false)}
            title="Back to notes"
            className="rounded p-0.5 text-neutral-400 hover:text-neutral-200 transition-colors"
          >
            <ArrowLeft size={14} />
          </button>
          <span className="text-xs font-semibold uppercase tracking-wider text-neutral-500">
            Trash
          </span>
        </div>

        <div className="flex-1 overflow-y-auto">
          {trashed.length === 0 && (
            <p className="px-4 py-6 text-center text-xs text-neutral-600">Trash is empty</p>
          )}
          {trashed.map((note) => (
            <EntityListItem
              key={note.id}
              title={excerpt(note.content)}
              subtitle={`Trashed ${formatDate(note.updatedAt)}`}
              selected={false}
              onSelect={() => {}}
              actions={
                <>
                  <button
                    onClick={(e) => {
                      e.stopPropagation()
                      restoreNote.mutate(note.id)
                    }}
                    title="Restore"
                    className="rounded p-0.5 text-neutral-500 hover:text-green-400 transition-colors"
                  >
                    <RotateCcw size={14} />
                  </button>
                  <button
                    onClick={(e) => {
                      e.stopPropagation()
                      if (note.id === selectedNoteId) onSelect('')
                      hardDeleteNote.mutate(note.id)
                    }}
                    title="Delete forever"
                    className="rounded p-0.5 text-neutral-500 hover:text-red-400 transition-colors"
                  >
                    <Trash2 size={14} />
                  </button>
                </>
              }
            />
          ))}
        </div>
      </div>
    )
  }

  return (
    <div className="flex h-full w-full flex-col">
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
              <DropdownMenu>
                <DropdownMenuTrigger
                  onClick={(e) => e.stopPropagation()}
                  title="More"
                  className="rounded p-0.5 text-neutral-500 hover:text-neutral-200 transition-colors outline-none"
                >
                  <MoreHorizontal size={14} />
                </DropdownMenuTrigger>
                <DropdownMenuContent onClick={(e) => e.stopPropagation()}>
                  <DropdownMenuItem
                    onSelect={() =>
                      updateNote.mutate({ id: note.id, body: { is_pinned: !note.isPinned } })
                    }
                  >
                    <Pin size={14} />
                    {note.isPinned ? 'Unpin' : 'Pin'}
                  </DropdownMenuItem>
                  <DropdownMenuSeparator />
                  <DropdownMenuItem
                    variant="destructive"
                    onSelect={() => {
                      if (note.id === selectedNoteId) onSelect('')
                      deleteNote.mutate(note.id)
                    }}
                  >
                    <Trash2 size={14} />
                    Move to trash
                  </DropdownMenuItem>
                </DropdownMenuContent>
              </DropdownMenu>
            }
          />
        ))}
      </div>

      <button
        onClick={() => setShowTrash(true)}
        className="flex items-center gap-2 border-t border-neutral-800 px-3 py-2.5 text-xs text-neutral-500 hover:bg-neutral-900 hover:text-neutral-300 transition-colors"
      >
        <Trash2 size={14} />
        Trash{trashed.length > 0 ? ` (${trashed.length})` : ''}
      </button>
    </div>
  )
}
