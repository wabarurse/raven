import { useLocalSearchParams } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { HnoteEngine } from '@hnote-engine'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { LinkPicker } from '@/components/LinkPicker'

export default function HnoteEditorScreen() {
  const { id } = useLocalSearchParams<{ id: string }>()
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <HnoteEngine
        hnoteId={id}
        isMobile={true}
        renderLinkPicker={({ entityId, onClose }) => (
          <LinkPicker entityType="hnote" entityId={entityId} onClose={onClose} />
        )}
      />
    </ErrorBoundary>
  )
}
