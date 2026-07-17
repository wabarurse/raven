import { ErrorBoundary } from 'react-error-boundary'
import { HnotesList } from './HnotesList'
import { FeatureShell } from '../../components/FeatureShell'
import { ScreenErrorFallback } from '../../components/ScreenErrorFallback'
import { HnoteEngine } from '../../components/HnoteEngine'
import { LinkPicker } from '../../components/LinkPicker'
import { useAppState } from '../../lib/appState'

export function HnoteScreen() {
  const { selectedByView, setSelected } = useAppState()
  const selectedId = selectedByView.hnotes
  const setSelectedId = (id: string | undefined) => setSelected('hnotes', id)

  return (
    <FeatureShell list={<HnotesList selectedHnoteId={selectedId} onSelect={setSelectedId} />}>
      <div className="flex-1 overflow-hidden">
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
    </FeatureShell>
  )
}
