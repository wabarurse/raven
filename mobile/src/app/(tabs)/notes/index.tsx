import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateNote, useDeleteNote, useNotes, useUpdateNote } from '@/hooks/useNotes'
import type { Note } from '@/lib/api/types'

function formatDate(iso: string) {
  return new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
}

function excerpt(content: string) {
  const first = content.split('\n').find((l) => l.trim()) ?? ''
  return first.replace(/^#+\s*/, '').slice(0, 80) || 'Empty note'
}

function NoteRow({
  note,
  onPress,
  onPin,
  onDelete,
}: {
  note: Note
  onPress: () => void
  onPin: () => void
  onDelete: () => void
}) {
  return (
    <TouchableOpacity style={styles.row} onPress={onPress} activeOpacity={0.7}>
      <View style={styles.rowContent}>
        <Text style={styles.rowTitle} numberOfLines={1}>
          {excerpt(note.content)}
        </Text>
        <Text style={styles.rowDate}>{formatDate(note.updatedAt)}</Text>
      </View>
      <View style={styles.rowActions}>
        <TouchableOpacity onPress={onPin} hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}>
          <Text style={styles.actionIcon}>{note.isPinned ? '📌' : '🖈'}</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={onDelete}
          hitSlop={{ top: 8, bottom: 8, left: 8, right: 8 }}
          style={{ marginLeft: 8 }}
        >
          <Text style={styles.deleteIcon}>×</Text>
        </TouchableOpacity>
      </View>
    </TouchableOpacity>
  )
}

function NotesContent() {
  const router = useRouter()
  const { data: notes = [] } = useNotes()
  const createNote = useCreateNote()
  const updateNote = useUpdateNote()
  const deleteNote = useDeleteNote()

  const handleCreate = useCallback(() => {
    createNote.mutate({ content: '' }, { onSuccess: (note) => router.push(`/notes/${note.id}`) })
  }, [createNote, router])

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      {/* Header */}
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Notes</Text>
        <TouchableOpacity
          style={styles.newButton}
          onPress={handleCreate}
          disabled={createNote.isPending}
        >
          <Text style={styles.newButtonText}>+ New</Text>
        </TouchableOpacity>
      </View>

      {/* Notes list */}
      <FlatList
        data={notes}
        keyExtractor={(n) => n.id}
        renderItem={({ item }) => (
          <NoteRow
            note={item}
            onPress={() => router.push(`/notes/${item.id}`)}
            onPin={() => updateNote.mutate({ id: item.id, body: { is_pinned: !item.isPinned } })}
            onDelete={() => deleteNote.mutate(item.id)}
          />
        )}
        ListEmptyComponent={
          <Text style={styles.empty}>No notes yet. Tap &quot;+ New&quot; to create one.</Text>
        }
        contentContainerStyle={notes.length === 0 ? styles.emptyContainer : undefined}
      />
    </SafeAreaView>
  )
}

export default function NotesScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <NotesContent />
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
  actionIcon: { fontSize: 14 },
  deleteIcon: { fontSize: 18, color: '#525252', fontWeight: '300' },
  empty: { fontSize: 13, color: '#525252', textAlign: 'center', paddingTop: 24 },
  emptyContainer: { flex: 1, justifyContent: 'center' },
})
