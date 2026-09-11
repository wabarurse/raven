import { useLocalSearchParams, useRouter } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteNote, useNote, useUpdateNote } from '@/hooks/useNotes'
import { NotesEngine } from '@/components/NotesEngine'
import { useState } from 'react'

function NoteEditorContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: note, isLoading } = useNote(id)
  const deleteNote = useDeleteNote()
  const updateNote = useUpdateNote()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)

  function handleDelete() {
    if (!id) return
    deleteNote.mutate(id, { onSuccess: () => router.back() })
  }

  if (isLoading) {
    return (
      <View style={styles.center}>
        <ActivityIndicator color="#737373" />
      </View>
    )
  }

  if (!note) return null

  return (
    <SafeAreaView style={styles.container} edges={['bottom']}>
      {/* Toolbar */}
      <View style={styles.toolbar}>
        <TouchableOpacity onPress={() => setLinkPickerOpen(true)} style={styles.linkButton}>
          <Text style={styles.linkButtonText}>Link...</Text>
        </TouchableOpacity>
        <TouchableOpacity
          onPress={handleDelete}
          disabled={deleteNote.isPending}
          style={styles.deleteButton}
        >
          <Text style={styles.deleteButtonText}>Delete</Text>
        </TouchableOpacity>
      </View>

      {linkPickerOpen && id && (
        <LinkPicker entityType="note" entityId={id} onClose={() => setLinkPickerOpen(false)} />
      )}

      <TextInput
        key={`${note.id}:${note.title}`}
        accessibilityLabel="Note title"
        defaultValue={note.title}
        placeholder="Note title"
        placeholderTextColor="#737373"
        style={{ color: '#e5e5e5', fontSize: 24, fontWeight: '600', padding: 16 }}
        returnKeyType="done"
        onEndEditing={event => {
          if (event.nativeEvent.text !== note.title) {
            updateNote.mutate({ id: note.id, body: { title: event.nativeEvent.text } })
          }
        }}
      />
      <NotesEngine noteId={note.id} initialContent={note.content} />
    </SafeAreaView>
  )
}

export default function NoteEditorScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <NoteEditorContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#0a0a0a' },
  toolbar: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    gap: 8,
  },
  linkButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#262626',
    marginLeft: 'auto',
  },
  linkButtonText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
  deleteButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#1a0000',
  },
  deleteButtonText: { fontSize: 12, color: '#f87171' },
})
