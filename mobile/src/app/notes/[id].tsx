import { useLocalSearchParams, useRouter } from 'expo-router'
import { useCallback, useEffect, useRef, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import {
  ActivityIndicator,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native'
import Markdown from 'react-native-markdown-display'
import { SafeAreaView } from 'react-native-safe-area-context'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteNote, useNote, useUpdateNote } from '@/hooks/useNotes'

const AUTOSAVE_DELAY_MS = 800

function NoteEditorContent() {
  const { id } = useLocalSearchParams<{ id: string }>()
  const router = useRouter()
  const { data: note, isLoading } = useNote(id)
  const updateNote = useUpdateNote()
  const deleteNote = useDeleteNote()

  const [content, setContent] = useState('')
  const [mode, setMode] = useState<'view' | 'edit'>('view')
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const autosaveTimer = useRef<ReturnType<typeof setTimeout> | null>(null)
  const initialised = useRef(false)

  // Seed content once on load
  useEffect(() => {
    if (note && !initialised.current) {
      setContent(note.content)
      initialised.current = true
    }
  }, [note])

  const scheduleAutosave = useCallback(
    (value: string) => {
      if (!id) return
      if (autosaveTimer.current) clearTimeout(autosaveTimer.current)
      autosaveTimer.current = setTimeout(() => {
        updateNote.mutate({ id, body: { content: value } })
      }, AUTOSAVE_DELAY_MS)
    },
    [id, updateNote],
  )

  const handleChangeText = useCallback(
    (value: string) => {
      setContent(value)
      scheduleAutosave(value)
    },
    [scheduleAutosave],
  )

  function handleDone() {
    if (autosaveTimer.current) {
      clearTimeout(autosaveTimer.current)
      autosaveTimer.current = null
      if (id) updateNote.mutate({ id, body: { content } })
    }
    setMode('view')
  }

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
          onPress={mode === 'edit' ? handleDone : () => setMode('edit')}
          style={styles.editButton}
        >
          <Text style={styles.editButtonText}>{mode === 'edit' ? 'Done' : 'Edit'}</Text>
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

      {mode === 'edit' ? (
        <TextInput
          style={styles.editor}
          value={content}
          onChangeText={handleChangeText}
          multiline
          placeholder="Write in markdown..."
          placeholderTextColor="#404040"
          textAlignVertical="top"
          autoCorrect={false}
          spellCheck={false}
          autoFocus
        />
      ) : content.trim() ? (
        <ScrollView style={styles.viewer} contentContainerStyle={styles.viewerContent}>
          <Markdown style={markdownStyles}>{content}</Markdown>
        </ScrollView>
      ) : (
        <TouchableOpacity style={styles.emptyState} onPress={() => setMode('edit')}>
          <Text style={styles.emptyStateText}>Empty note — tap Edit to write</Text>
        </TouchableOpacity>
      )}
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
  editButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#262626',
  },
  editButtonText: { fontSize: 12, color: '#d4d4d4', fontWeight: '500' },
  deleteButton: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 8,
    backgroundColor: '#1a0000',
  },
  deleteButtonText: { fontSize: 12, color: '#f87171' },
  editor: {
    flex: 1,
    padding: 16,
    fontSize: 15,
    lineHeight: 24,
    color: '#e5e5e5',
    fontFamily: 'monospace',
  },
  viewer: { flex: 1 },
  viewerContent: { padding: 16 },
  emptyState: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 24 },
  emptyStateText: { fontSize: 13, color: '#525252' },
})

const markdownStyles = StyleSheet.create({
  body: { color: '#e5e5e5', fontSize: 15, lineHeight: 22 },
  heading1: { color: '#e5e5e5', fontSize: 24, fontWeight: '700', marginTop: 16, marginBottom: 8 },
  heading2: { color: '#e5e5e5', fontSize: 20, fontWeight: '700', marginTop: 14, marginBottom: 6 },
  heading3: { color: '#e5e5e5', fontSize: 17, fontWeight: '600', marginTop: 12, marginBottom: 6 },
  heading4: { color: '#d4d4d4', fontSize: 15, fontWeight: '600', marginTop: 10, marginBottom: 4 },
  heading5: { color: '#d4d4d4', fontSize: 14, fontWeight: '600', marginTop: 8, marginBottom: 4 },
  heading6: { color: '#737373', fontSize: 13, fontWeight: '600', marginTop: 8, marginBottom: 4 },
  paragraph: { marginTop: 0, marginBottom: 12 },
  link: { color: '#3b82f6' },
  blockquote: {
    backgroundColor: '#171717',
    borderLeftWidth: 3,
    borderLeftColor: '#404040',
    paddingHorizontal: 12,
    paddingVertical: 4,
    marginVertical: 8,
  },
  code_inline: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    paddingHorizontal: 4,
    borderRadius: 4,
  },
  code_block: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    padding: 12,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: '#262626',
  },
  fence: {
    backgroundColor: '#171717',
    color: '#e5e5e5',
    fontFamily: 'monospace',
    fontSize: 14,
    padding: 12,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: '#262626',
  },
  list_item: { marginBottom: 4 },
  bullet_list: { marginBottom: 12 },
  ordered_list: { marginBottom: 12 },
  hr: { backgroundColor: '#262626', height: 1, marginVertical: 16 },
  table: { borderWidth: 1, borderColor: '#262626', borderRadius: 6, marginVertical: 8 },
  th: {
    backgroundColor: '#171717',
    padding: 6,
    borderColor: '#262626',
    color: '#e5e5e5',
    fontWeight: '600',
  },
  td: { padding: 6, borderColor: '#262626', color: '#e5e5e5' },
  tr: { borderBottomWidth: 1, borderColor: '#262626' },
})
