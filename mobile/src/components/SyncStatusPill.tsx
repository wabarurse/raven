import { syncNow, useSyncStatus } from '@notes-engine'
import { Text, TouchableOpacity } from 'react-native'
import { useSafeAreaInsets } from 'react-native-safe-area-context'

/**
 * Subtle, non-blocking background-sync indicator pinned above the tab bar. Only
 * visible while a pull/push is actually in flight — never an obstructive
 * spinner over the data.
 */
export function SyncStatusPill({ inline = false }: { inline?: boolean }) {
  const status = useSyncStatus()
  const insets = useSafeAreaInsets()
  if (!inline && status !== 'error') return null
  const busy = status === 'pulling' || status === 'pushing'
  const label = busy ? 'Syncing…' : status === 'error' ? 'Saved locally · Retry sync' : status === 'pending' ? 'Waiting to sync' : 'Synced'

  return (
    <TouchableOpacity accessibilityRole="button" accessibilityLabel={busy ? 'Syncing notes' : 'Sync now'} disabled={busy} onPress={() => void syncNow()}
      style={inline ? { minHeight: 44, justifyContent: 'center', paddingHorizontal: 8 } : {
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
    </TouchableOpacity>
  )
}
