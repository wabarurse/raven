import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import {
  ActivityIndicator,
  Alert,
  FlatList,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
} from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import Toast from 'react-native-toast-message'
import { listScreenStyles } from '@/components/list-screen.styles'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import {
  useCreateHnote,
  useDeleteHnote,
  useHnotes,
  useSyncNow,
  useSyncStatus,
} from '@hnote-engine'
import type { Hnote } from '@hnote-engine'
import { formatDate } from '@/lib/format'

function HnoteRow({
  hnote,
  onPress,
  onDelete,
}: {
  hnote: Hnote
  onPress: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity style={styles.row} onPress={onPress} activeOpacity={0.7}>
      <View style={styles.rowContent}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {hnote.title ?? 'Untitled'}
        </Text>
        <Text style={styles.rowDate}>{formatDate(hnote.updatedAt)}</Text>
      </View>
      <View style={styles.rowActions}>
        <TouchableOpacity onPress={onDelete} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
          <Text style={styles.deleteIcon}>×</Text>
        </TouchableOpacity>
      </View>
    </TouchableOpacity>
  )
}

function HnotesContent() {
  const router = useRouter()
  const { data: hnotes = [], isLoading } = useHnotes()
  const createHnote = useCreateHnote()
  const deleteHnote = useDeleteHnote()
  const { syncNow, syncing } = useSyncNow()
  const syncStatus = useSyncStatus()

  const handleCreate = useCallback(() => {
    createHnote.mutate({}, { onSuccess: (hnote) => router.push(`/hnotes/${hnote.id}`) })
  }, [createHnote, router])

  const handleSyncNow = useCallback(async () => {
    try {
      const result = await syncNow()
      Toast.show({
        type: 'success',
        text1: result.pushed ? 'Synced to server' : 'Already up to date',
      })
    } catch (err) {
      console.warn('Manual sync failed', err)
      Toast.show({ type: 'error', text1: 'Sync failed', text2: 'Changes are safe on this device.' })
    }
  }, [syncNow])

  const handleDelete = useCallback(
    (hnote: Hnote) => {
      Alert.alert('Delete Notebook', 'Delete this handwritten note? This cannot be undone.', [
        { text: 'Cancel', style: 'cancel' },
        {
          text: 'Delete',
          style: 'destructive',
          onPress: () => deleteHnote.mutate(hnote.id),
        },
      ])
    },
    [deleteHnote],
  )

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      {/* Header */}
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Handwritten</Text>
        <View style={syncStyles.headerActions}>
          <TouchableOpacity
            style={syncStyles.syncButton}
            onPress={handleSyncNow}
            disabled={syncing || syncStatus.syncing}
          >
            {syncing || syncStatus.syncing ? (
              <ActivityIndicator size="small" color="#737373" />
            ) : (
              <Text style={syncStyles.syncButtonText}>
                {syncStatus.pendingChanges > 0 ? `Sync (${syncStatus.pendingChanges})` : 'Sync'}
              </Text>
            )}
          </TouchableOpacity>
          <TouchableOpacity
            style={styles.newButton}
            onPress={handleCreate}
            disabled={createHnote.isPending}
          >
            <Text style={styles.newButtonText}>+ New</Text>
          </TouchableOpacity>
        </View>
      </View>
      <Text style={syncStyles.lastSynced}>
        {syncStatus.lastPushAt
          ? `Last synced ${formatDate(syncStatus.lastPushAt)}`
          : 'Not synced yet'}
      </Text>

      {/* List */}
      {isLoading ? (
        <View style={styles.center}>
          <ActivityIndicator color="#737373" />
        </View>
      ) : (
        <FlatList
          data={hnotes}
          keyExtractor={(h) => h.id}
          renderItem={({ item }) => (
            <HnoteRow
              hnote={item}
              onPress={() => router.push(`/hnotes/${item.id}`)}
              onDelete={() => handleDelete(item)}
            />
          )}
          ListEmptyComponent={
            <Text style={styles.empty}>No handwritten notes yet. Tap &quot;+ New&quot; to create one.</Text>
          }
          contentContainerStyle={hnotes.length === 0 ? styles.emptyContainer : undefined}
        />
      )}
    </SafeAreaView>
  )
}

export default function HnotesScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <HnotesContent />
    </ErrorBoundary>
  )
}

const styles = listScreenStyles

const syncStyles = StyleSheet.create({
  headerActions: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  syncButton: {
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 8,
    backgroundColor: '#262626',
    minWidth: 60,
    alignItems: 'center',
  },
  syncButtonText: { fontSize: 13, color: '#d4d4d4', fontWeight: '500' },
  lastSynced: { fontSize: 11, color: '#525252', paddingHorizontal: 16, paddingBottom: 4 },
})
