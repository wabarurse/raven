import { useSyncStatus } from '@notes-engine'
import { Text, View } from 'react-native'
import { useSafeAreaInsets } from 'react-native-safe-area-context'

/**
 * Subtle, non-blocking background-sync indicator pinned above the tab bar. Only
 * visible while a pull/push is actually in flight — never an obstructive
 * spinner over the data.
 */
export function SyncStatusPill() {
  const status = useSyncStatus()
  const insets = useSafeAreaInsets()
  if (status === 'idle') return null
  const label = status === 'pulling' ? 'Pulling from cloud…' : 'Pushing to cloud…'

  return (
    <View
      pointerEvents="none"
      style={{
        position: 'absolute',
        bottom: insets.bottom + 60,
        alignSelf: 'center',
        backgroundColor: 'rgba(23,23,23,0.9)',
        borderRadius: 999,
        paddingHorizontal: 12,
        paddingVertical: 6,
      }}
    >
      <Text style={{ color: '#a3a3a3', fontSize: 12 }}>{label}</Text>
    </View>
  )
}
