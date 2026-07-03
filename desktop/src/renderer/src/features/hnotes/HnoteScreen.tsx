import { useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { HnotesList } from './HnotesList'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { HnoteEngine } from '../../components/HnoteEngine'
import { LinkPicker } from '../../components/LinkPicker'

export function HnoteScreen() {
  const [selectedId, setSelectedId] = useState<string | undefined>(undefined)

  return (
    <div className="flex h-full overflow-hidden">
      <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
        <HnotesList selectedHnoteId={selectedId} onSelect={setSelectedId} />
      </ErrorBoundary>

      <div className="flex-1 overflow-hidden border-l border-neutral-800">
        <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
          {selectedId ? (
            <HnoteEngine
              hnoteId={selectedId}
              isMobile={false}
              onDeleted={() => setSelectedId(undefined)}
              renderLinkPicker={({ entityId, onClose }) => (
                <LinkPicker entityType="hnote" entityId={entityId} onClose={onClose} />
              )}
            />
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
