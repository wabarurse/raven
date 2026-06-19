import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import {
  ActivityIndicator,
  Alert,
  FlatList,
  Image,
  StyleSheet,
  Text,
  TouchableOpacity,
  View,
} from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateHnote, useDeleteHnote, useHnotes } from '@/hooks/useHnotes'
import type { Hnote } from '@/lib/api/types'

function HnoteCard({
  hnote,
  onPress,
  onDelete,
}: {
  hnote: Hnote
  onPress: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity
      style={styles.card}
      onPress={onPress}
      onLongPress={onDelete}
      activeOpacity={0.75}
    >
      <View style={styles.cardPreview}>
        {hnote.previewUrl ? (
          <Image
            source={{ uri: hnote.previewUrl }}
            style={styles.cardImage}
            resizeMode="cover"
          />
        ) : (
          <View style={styles.cardPlaceholder}>
            <Text style={styles.cardPlaceholderIcon}>✏️</Text>
          </View>
        )}
      </View>
      <View style={styles.cardFooter}>
        <Text style={styles.cardTitle} numberOfLines={1}>
          {hnote.title ?? 'Untitled'}
        </Text>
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

      {/* Grid */}
      {isLoading ? (
        <View style={styles.center}>
          <ActivityIndicator color="#737373" />
        </View>
      ) : hnotes.length === 0 ? (
        <View style={styles.center}>
          <Text style={styles.empty}>No handwritten notes yet.</Text>
          <Text style={styles.emptyHint}>Open this screen on your iPad to draw.</Text>
        </View>
      ) : (
        <FlatList
          data={hnotes}
          keyExtractor={(h) => h.id}
          numColumns={3}
          renderItem={({ item }) => (
            <HnoteCard
              hnote={item}
              onPress={() => router.push(`/hnotes/${item.id}`)}
              onDelete={() => handleDelete(item)}
            />
          )}
          contentContainerStyle={styles.grid}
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
  empty: { fontSize: 14, color: '#525252' },
  emptyHint: { fontSize: 12, color: '#404040' },
  grid: { padding: 12, gap: 8 },
  card: {
    flex: 1 / 3,
    margin: 4,
    borderRadius: 10,
    borderWidth: 1,
    borderColor: '#262626',
    backgroundColor: '#171717',
    overflow: 'hidden',
  },
  cardPreview: { aspectRatio: 4 / 3, backgroundColor: '#262626' },
  cardImage: { width: '100%', height: '100%' },
  cardPlaceholder: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
  cardPlaceholderIcon: { fontSize: 22, color: '#404040' },
  cardFooter: { paddingHorizontal: 6, paddingVertical: 4 },
  cardTitle: { fontSize: 11, color: '#a3a3a3' },
})
