import { useRouter } from 'expo-router'
import { useCallback } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { FlatList, StyleSheet, Text, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { listScreenStyles } from '@/components/list-screen.styles'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateNote, useDeleteNote, useNotes, useUpdateNote } from '@/hooks/useNotes'
import type { Note } from '@/lib/api/types'
import { formatDate } from '@/lib/format'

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
  ...listScreenStyles,
  actionIcon: { fontSize: 14 },
})
