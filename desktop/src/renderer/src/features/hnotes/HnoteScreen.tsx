import { useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { HnotesList } from './HnotesList'
import { HnoteViewer } from './HnoteViewer'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { useHnotes } from '../../hooks/useHnotes'
import { useAppState } from '../../lib/appState'

export function HnoteScreen() {
  const { activeCategoryId } = useAppState()
  const [selectedId, setSelectedId] = useState<string | undefined>(undefined)
  const { data: hnotes = [] } = useHnotes(activeCategoryId)

  const selectedHnote = hnotes.find((h) => h.id === selectedId)

  return (
    <div className="flex h-full overflow-hidden">
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <div className="flex h-full" style={{ width: '340px', flexShrink: 0 }}>
          <HnotesList
            categoryId={activeCategoryId}
            selectedHnoteId={selectedId}
            onSelect={setSelectedId}
          />
        </div>
      </ErrorBoundary>

      <div className="flex-1 overflow-hidden border-l border-neutral-800">
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          {selectedHnote ? (
            <HnoteViewer hnote={selectedHnote} onDeleted={() => setSelectedId(undefined)} />
          ) : (
            <div className="flex h-full items-center justify-center">
              <p className="text-sm text-neutral-600">Select a handwritten note</p>
            </div>
          )}
        </ErrorBoundary>
      </div>
    </div>
  )
}
