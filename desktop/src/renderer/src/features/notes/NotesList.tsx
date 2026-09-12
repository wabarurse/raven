import { useMemo, useState } from 'react'
import { buildNoteIndex, searchNotes } from '@notes-engine'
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
  onSelect: (id: string, offset?: number) => void
}

export function NotesList({ selectedNoteId, onSelect }: Props) {
  const [showTrash, setShowTrash] = useState(false)
  const [query, setQuery] = useState('')
  const [sort, setSort] = useState(() => localStorage.getItem('twozero.notes.sort') ?? 'created')
  const [folder, setFolder] = useState('')
  const [moving, setMoving] = useState<Note | null>(null)
  const [destination, setDestination] = useState('')
  const { data: notes = [] } = useNotes()
  const { data: trashed = [] } = useTrashedNotes()
  const createNote = useCreateNote()
  const updateNote = useUpdateNote()
  const deleteNote = useDeleteNote()
  const restoreNote = useRestoreNote()
  const hardDeleteNote = useHardDeleteNote()
  const index = useMemo(() => buildNoteIndex(notes), [notes])
  const matches = useMemo(() => searchNotes(index, query), [index, query])
  const visible = matches.filter(result => !folder || result.note.title.startsWith(folder + '/')).sort((a, b) => {
    if (query) return b.score - a.score
    const first = notes.find(n => n.id === a.note.id)!, second = notes.find(n => n.id === b.note.id)!
    return Number(second.isPinned) - Number(first.isPinned) || (sort === 'title' ? first.title.localeCompare(second.title) : sort === 'updated' ? second.updatedAt.localeCompare(first.updatedAt) : second.createdAt.localeCompare(first.createdAt))
  })
  const folders = [...new Set(notes.flatMap(n => n.title.includes('/') ? [n.title.slice(0, n.title.lastIndexOf('/'))] : []))].sort()

  function handleCreate() {
    createNote.mutate({ content: '', ...(folder ? { title: folder + '/Untitled' } : {}) }, { onSuccess: (note: Note) => onSelect(note.id) })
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
              title={note.title}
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

      <div className="border-b border-neutral-800 p-2 text-xs text-neutral-300">
        <input aria-label="Search notes" placeholder="Search notes and content…" value={query} onChange={e => setQuery(e.target.value)} className="mb-2 w-full rounded bg-neutral-900 px-2 py-2 outline-none" />
        <div className="flex gap-1"><select aria-label="Sort notes" className="min-w-0 flex-1 rounded bg-neutral-900 p-1" value={sort} onChange={e => { setSort(e.target.value); localStorage.setItem('twozero.notes.sort', e.target.value) }}><option value="created">Created</option><option value="updated">Modified</option><option value="title">Name</option></select>
        <select aria-label="Note folder" className="min-w-0 flex-1 rounded bg-neutral-900 p-1" value={folder} onChange={e => setFolder(e.target.value)}><option value="">All folders</option>{folders.map(f => <option key={f}>{f}</option>)}</select></div>
      </div>
      <div className="flex-1 overflow-y-auto">
        {notes.length === 0 && (
          <p className="px-4 py-6 text-center text-xs text-neutral-600">No notes yet</p>
        )}
        {visible.map(({ note: found, excerpt, offset }) => { const note = notes.find(n => n.id === found.id)!; return (
          <EntityListItem
            key={note.id}
            title={note.title}
            subtitle={query ? excerpt : formatDate(note.updatedAt)}
            selected={selectedNoteId === note.id}
            onSelect={() => onSelect(note.id, query ? offset : undefined)}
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
                  <DropdownMenuItem onSelect={() => { setMoving(note); setDestination(note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '') }}>Move to folder…</DropdownMenuItem>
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
        ) })}
        {query && !visible.length && <p className="p-4 text-xs text-neutral-500">No matching notes</p>}
      </div>

      <button
        onClick={() => setShowTrash(true)}
        className="flex items-center gap-2 border-t border-neutral-800 px-3 py-2.5 text-xs text-neutral-500 hover:bg-neutral-900 hover:text-neutral-300 transition-colors"
      >
        <Trash2 size={14} />
        Trash{trashed.length > 0 ? ` (${trashed.length})` : ''}
      </button>
      {moving && <div role="dialog" aria-label="Move note" className="absolute inset-x-2 top-20 z-20 rounded border border-neutral-700 bg-neutral-900 p-3 text-sm text-neutral-200">
        <label>Folder<input aria-label="Destination folder" autoFocus value={destination} onChange={e => setDestination(e.target.value)} placeholder="Projects/Ideas (empty for root)" className="my-2 w-full rounded bg-neutral-800 p-2" /></label>
        <button onClick={() => { const folder = destination.trim().replace(/^\/+|\/+$/g, ''); updateNote.mutate({ id: moving.id, body: { title: (folder ? folder + '/' : '') + moving.title.split('/').at(-1) } }); setMoving(null) }} className="mr-3 text-violet-300">Move</button><button onClick={() => setMoving(null)}>Cancel</button>
      </div>}
    </div>
  )
}
