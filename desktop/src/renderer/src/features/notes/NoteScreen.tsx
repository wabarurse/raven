import { useState } from 'react'
import { FileDown } from 'lucide-react'
import { ErrorBoundary } from 'react-error-boundary'
import { NotesList } from './NotesList'
import { NoteLinksHeader } from './NoteLinksHeader'
import { NotesEngine } from '../../components/NotesEngine'
import { FeatureShell } from '../../components/FeatureShell'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { LinkPicker } from '../../components/LinkPicker'
import { useNotes } from '../../hooks/useNotes'
import { exportNotePdf } from '../../lib/exportNotePdf'
import { useAppState } from '../../lib/appState'

export function NoteScreen() {
  const { selectedByView, setSelected } = useAppState()
  const selectedNoteId = selectedByView.notes
  const setSelectedNoteId = (id: string | undefined) => setSelected('notes', id)
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const { data: notes = [] } = useNotes()

  const selectedNote = notes.find((n) => n.id === selectedNoteId)

  return (
    <FeatureShell list={<NotesList selectedNoteId={selectedNoteId} onSelect={setSelectedNoteId} />}>
      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedNote ? (
          <>
            {/* Header: links + link picker trigger */}
            <div className="flex items-center justify-between gap-3 border-b border-neutral-800 px-4 py-2 shrink-0">
              <NoteLinksHeader noteId={selectedNote.id} onNavigateToNote={setSelectedNoteId} />
              <div className="flex shrink-0 items-center gap-2">
                <button
                  onClick={() => exportNotePdf(selectedNote)}
                  title="Export note as PDF"
                  className="flex items-center gap-1.5 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
                >
                  <FileDown size={13} />
                  Export PDF
                </button>
                <button
                  onClick={() => setLinkPickerOpen(true)}
                  className="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors"
                >
                  Link...
                </button>
              </div>
            </div>
            {linkPickerOpen && (
              <LinkPicker
                entityType="note"
                entityId={selectedNote.id}
                onClose={() => setLinkPickerOpen(false)}
              />
            )}

            {/* Editor */}
            <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
              <div className="note-scroll-container flex-1 overflow-y-auto">
                <div className="px-6 py-6">
                  <NotesEngine
                    noteId={selectedNote.id}
                    initialContent={selectedNote.content}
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
