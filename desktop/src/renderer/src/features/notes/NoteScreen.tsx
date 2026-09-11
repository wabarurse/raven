import { useEffect, useState } from 'react'
import { ArrowLeft, FileDown } from 'lucide-react'
import { ErrorBoundary } from 'react-error-boundary'
import { NotesList } from './NotesList'
import { NotesEngine } from '../../components/NotesEngine'
import { FeatureShell } from '../../components/FeatureShell'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { useNotes, useUpdateNote } from '../../hooks/useNotes'
import { exportNotePdf } from '../../lib/exportNotePdf'
import { useLegacyWikiLinks } from '../../hooks/useLegacyWikiLinks'
import { useAppState } from '../../lib/appState'

function NoteTitle({ id, title }: { id: string; title: string }) {
  const [draft, setDraft] = useState(title)
  const [editing, setEditing] = useState(false)
  const update = useUpdateNote()
  useEffect(() => { if (!editing) setDraft(title) }, [title, editing])
  return <input
    aria-label="Note title"
    className="mb-5 w-full bg-transparent text-2xl font-semibold text-neutral-100 outline-none placeholder:text-neutral-600"
    value={draft}
    placeholder="Note title"
    onFocus={() => setEditing(true)}
    onChange={event => setDraft(event.target.value)}
    onBlur={() => {
      if (draft !== title) update.mutate({ id, body: { title: draft } })
      setEditing(false)
    }}
    onKeyDown={event => { if (event.key === 'Enter') event.currentTarget.blur() }}
  />
}

export function NoteScreen() {
  const migration = useLegacyWikiLinks()
  const { selectedByView, setSelected } = useAppState()
  const selectedNoteId = selectedByView.notes
  const [history, setHistory] = useState<string[]>([])
  const { data: notes = [] } = useNotes()

  const selectedNote = notes.find((n) => n.id === selectedNoteId)
  const availableHistory = history.filter((id) => notes.some((note) => note.id === id))

  function selectNote(id: string) {
    if (id === selectedNoteId) return
    setHistory([])
    setSelected('notes', id)
  }

  function navigateToNote(id: string) {
    if (id === selectedNoteId || !notes.some((note) => note.id === id)) return
    if (selectedNoteId) setHistory((previous) => [...previous, selectedNoteId])
    setSelected('notes', id)
  }

  function goBack() {
    const previous = availableHistory.at(-1)
    if (!previous) return
    setHistory(availableHistory.slice(0, -1))
    setSelected('notes', previous)
  }

  if (migration.status !== 'ready') return (
    <div className="flex flex-1 items-center justify-center text-sm text-neutral-400">
      {migration.status === 'error' ? (
        <button onClick={migration.retry}>Could not restore note links. Retry</button>
      ) : 'Loading notes…'}
    </div>
  )

  return (
    <FeatureShell list={<NotesList selectedNoteId={selectedNoteId} onSelect={selectNote} />}>
      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedNote ? (
          <>
            <div className="flex items-center justify-between gap-3 border-b border-neutral-800 px-4 py-2 shrink-0">
              <button
                onClick={goBack}
                disabled={availableHistory.length === 0}
                className="flex items-center gap-1.5 rounded-md px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-800 disabled:opacity-40 disabled:cursor-default"
              >
                <ArrowLeft size={13} />
                Back
              </button>
              <div className="flex shrink-0 items-center gap-2">
                <button
                  onClick={() => exportNotePdf(selectedNote)}
                  title="Export note as PDF"
                  className="flex items-center gap-1.5 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
                >
                  <FileDown size={13} />
                  Export PDF
                </button>
              </div>
            </div>

            {/* Editor */}
            <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
              <div className="note-scroll-container flex-1 overflow-y-auto">
                <div className="px-6 py-6">
                  <NoteTitle key={selectedNote.id} id={selectedNote.id} title={selectedNote.title} />
                  <NotesEngine
                    noteId={selectedNote.id}
                    initialContent={selectedNote.content}
                    onNavigateToNote={navigateToNote}
                  />
                </div>
              </div>
            </ErrorBoundary>
          </>
        ) : (
          <div className="flex flex-1 items-center justify-center">
            <p className="text-sm text-neutral-600">Select a note or create one</p>
          </div>
        )}
      </div>
    </FeatureShell>
  )
}
