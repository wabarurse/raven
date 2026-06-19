import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, Alert, FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateHnote, useDeleteHnote, useHnotes } from '@/hooks/useHnotes'
import type { Hnote } from '@/lib/api/types'

function formatDate(iso: string) {
  return new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
}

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

  const handleCreate = useCallback(() => {
    createHnote.mutate({}, { onSuccess: (hnote) => router.push(`/hnotes/${hnote.id}`) })
  }, [createHnote, router])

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
        <TouchableOpacity
          style={styles.newButton}
          onPress={handleCreate}
          disabled={createHnote.isPending}
        >
          <Text style={styles.newButtonText}>+ New</Text>
        </TouchableOpacity>
      </View>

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

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  headerTitle: { fontSize: 17, fontWeight: '600', color: '#e5e5e5' },
  newButton: {
    backgroundColor: '#262626',
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 8,
  },
  newButtonText: { fontSize: 13, color: '#d4d4d4' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', gap: 6 },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#1a1a1a',
  },
  rowContent: { flex: 1, marginRight: 8 },
  rowTitle: { fontSize: 14, color: '#d4d4d4' },
  rowDate: { fontSize: 11, color: '#525252', marginTop: 2 },
  rowActions: { flexDirection: 'row', alignItems: 'center' },
  deleteIcon: { fontSize: 18, color: '#525252', fontWeight: '300' },
  empty: { fontSize: 13, color: '#525252', textAlign: 'center', paddingTop: 24 },
  emptyContainer: { flex: 1, justifyContent: 'center' },
})
