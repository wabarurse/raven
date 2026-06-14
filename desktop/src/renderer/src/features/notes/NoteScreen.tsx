import { useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { NotesList } from './NotesList'
import { NoteEditor } from '../../components/NoteEditor'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { useNotes, useUpdateNote } from '../../hooks/useNotes'
import { useCategories } from '../../hooks/useCategories'
import { useAppState } from '../../lib/appState'

export function NoteScreen() {
  const { activeCategoryId } = useAppState()
  const [selectedNoteId, setSelectedNoteId] = useState<string | undefined>(undefined)
  const { data: notes = [] } = useNotes(activeCategoryId)
  const { data: categories = [] } = useCategories()
  const updateNote = useUpdateNote()

  const selectedNote = notes.find((n) => n.id === selectedNoteId)

  return (
    <div className="flex h-full overflow-hidden">
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <NotesList
          categoryId={activeCategoryId}
          selectedNoteId={selectedNoteId}
          onSelect={setSelectedNoteId}
        />
      </ErrorBoundary>

      <div className="flex flex-1 flex-col overflow-hidden">
        {selectedNote ? (
          <>
            {/* Toolbar: category assignment */}
            <div className="flex items-center gap-2 border-b border-neutral-800 px-4 py-2 shrink-0">
              <span className="text-xs text-neutral-500">Category:</span>
              <select
                value={selectedNote.categoryId ?? ''}
                onChange={(e) =>
                  updateNote.mutate({
                    id: selectedNote.id,
                    body: { category_id: e.target.value || null },
                  })
                }
                className="rounded bg-neutral-800 px-2 py-1 text-xs text-neutral-300 outline-none focus:ring-1 focus:ring-neutral-600"
              >
                <option value="">None</option>
                {categories.map((cat) => (
                  <option key={cat.id} value={cat.id}>
                    {cat.name}
                  </option>
                ))}
              </select>
            </div>

            {/* Editor */}
            <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
              <div className="flex-1 overflow-y-auto p-6">
                <NoteEditor
                  noteId={selectedNote.id}
                  initialContent={selectedNote.content}
                />
              </div>
            </ErrorBoundary>
          </>
        ) : (
          <div className="flex flex-1 items-center justify-center">
            <p className="text-sm text-neutral-600">Select a note or create one</p>
          </div>
        )}
      </div>
    </div>
  )
}
