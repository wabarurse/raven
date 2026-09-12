import { useRouter } from 'expo-router'
import { useEffect, useMemo, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { Alert, FlatList, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { buildNoteIndex, searchNotes, useTrashedNotes, useRestoreNote } from '@notes-engine'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateNote, useDeleteNote, useNotes, useUpdateNote } from '@/hooks/useNotes'
import { formatDate } from '@/lib/format'
import Storage from 'expo-sqlite/kv-store'

function NotesContent() {
  const router = useRouter()
  const { data: notes = [] } = useNotes()
  const { data: trashed = [] } = useTrashedNotes()
  const create = useCreateNote(), update = useUpdateNote(), remove = useDeleteNote(), restore = useRestoreNote()
  const [query, setQuery] = useState('')
  const [trash, setTrash] = useState(false)
  const [sort, setSort] = useState<'updated' | 'title' | 'created'>('updated')
  useEffect(() => { void Storage.getItem('twozero.notes.sort').then(value => { if (value === 'updated' || value === 'title' || value === 'created') setSort(value) }).catch(() => {}) }, [])
  const [folder, setFolder] = useState('')
  const [moving, setMoving] = useState<string | null>(null)
  const [destination, setDestination] = useState('')
  const index = useMemo(() => buildNoteIndex(trash ? trashed : notes), [trash, trashed, notes])
  const results = searchNotes(index, query).filter(r => !folder || r.note.title.startsWith(folder + '/')).sort((a, b) => {
    if (query) return b.score - a.score
    const first = (trash ? trashed : notes).find(n => n.id === a.note.id)!, second = (trash ? trashed : notes).find(n => n.id === b.note.id)!
    return Number(second.isPinned) - Number(first.isPinned) || (sort === 'title' ? first.title.localeCompare(second.title) : sort === 'created' ? second.createdAt.localeCompare(first.createdAt) : second.updatedAt.localeCompare(first.updatedAt))
  })
  const folders = [...new Set(notes.flatMap(n => n.title.includes('/') ? [n.title.slice(0, n.title.lastIndexOf('/'))] : []))]
  const createNote = () => create.mutate({ ...(folder ? { title: folder + '/Untitled' } : {}) }, { onSuccess: note => router.push('/notes/' + note.id) })
  return <SafeAreaView style={styles.container} edges={['top']}>
    <View style={styles.header}><Text style={styles.title}>{trash ? 'Trash' : 'Notes'}</Text>
      <TouchableOpacity accessibilityRole="button" onPress={() => { setTrash(!trash); setFolder('') }} style={styles.button}><Text style={styles.label}>{trash ? 'Notes' : 'Trash'}</Text></TouchableOpacity>
      {!trash && <TouchableOpacity accessibilityRole="button" onPress={createNote} style={styles.button}><Text style={styles.accent}>+ New</Text></TouchableOpacity>}
    </View>
    <TextInput accessibilityLabel="Search notes" placeholder="Search notes and content…" placeholderTextColor="#9898a4" value={query} onChangeText={setQuery} style={styles.search} />
    <View style={styles.controls}>
      <TouchableOpacity style={styles.button} onPress={() => { const next = sort === 'updated' ? 'title' : sort === 'title' ? 'created' : 'updated'; setSort(next); void Storage.setItem('twozero.notes.sort', next) }}><Text style={styles.muted}>Sort: {sort}</Text></TouchableOpacity>
      <TouchableOpacity style={[styles.button, { flex: 1 }]} onPress={() => Alert.alert('Folders', undefined, [{ text: 'All folders', onPress: () => setFolder('') }, ...folders.map(f => ({ text: f, onPress: () => setFolder(f) })), { text: 'Cancel', style: 'cancel' }])}><Text style={styles.muted} numberOfLines={1}>{folder || 'All folders'} ▾</Text></TouchableOpacity>
    </View>
    {moving && <View style={styles.move}><Text style={styles.label}>Move to folder</Text><TextInput autoFocus accessibilityLabel="Destination folder" placeholder="Projects/Ideas (empty for root)" placeholderTextColor="#999" value={destination} onChangeText={setDestination} style={styles.search} /><View style={styles.controls}><TouchableOpacity style={styles.button} onPress={() => { const note = notes.find(n => n.id === moving); if (note) update.mutate({ id: moving, body: { title: (destination.trim() ? destination.trim().replace(/^\/+|\/+$/g, '') + '/' : '') + note.title.split('/').at(-1) } }); setMoving(null) }}><Text style={styles.accent}>Move</Text></TouchableOpacity><TouchableOpacity style={styles.button} onPress={() => setMoving(null)}><Text style={styles.label}>Cancel</Text></TouchableOpacity></View></View>}
    <FlatList data={results} keyExtractor={result => result.note.id} keyboardShouldPersistTaps="handled"
      renderItem={({ item: result }) => {
        const note = (trash ? trashed : notes).find(n => n.id === result.note.id)!
        return <View style={styles.row}><TouchableOpacity style={styles.rowContent} disabled={trash} onPress={() => router.push({ pathname: '/notes/[id]', params: { id: note.id, ...(query ? { offset: String(result.offset) } : {}) } })}>
          <Text style={styles.noteTitle} numberOfLines={2}>{note.isPinned ? '📌 ' : ''}{note.title}</Text>
          <Text style={styles.muted} numberOfLines={2}>{query ? result.excerpt : formatDate(note.updatedAt)}</Text>
        </TouchableOpacity>
        <TouchableOpacity accessibilityLabel={trash ? 'Restore ' + note.title : 'Actions for ' + note.title} style={styles.button} onPress={() => trash ? restore.mutate(note.id) : Alert.alert(note.title, undefined, [
          { text: note.isPinned ? 'Unpin' : 'Pin', onPress: () => update.mutate({ id: note.id, body: { is_pinned: !note.isPinned } }) },
          { text: 'Move to folder', onPress: () => { setMoving(note.id); setDestination(note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '') } },
          { text: 'Move to Trash', style: 'destructive', onPress: () => remove.mutate(note.id) }, { text: 'Cancel', style: 'cancel' },
        ])}><Text style={styles.accent}>{trash ? 'Restore' : '⋯'}</Text></TouchableOpacity></View>
      }}
      ListEmptyComponent={<Text style={styles.empty}>{query ? 'No matching notes' : trash ? 'Trash is empty' : 'Create your first note with + New.'}</Text>}
      contentContainerStyle={{ paddingBottom: 80 }} />
  </SafeAreaView>
}
export default function NotesScreen() { return <ErrorBoundary FallbackComponent={ScreenErrorFallback}><NotesContent /></ErrorBoundary> }
const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#1e1e24' }, header: { flexDirection: 'row', alignItems: 'center', padding: 12, borderBottomColor: '#35353f', borderBottomWidth: 1 }, title: { color: '#eee', fontWeight: '700', fontSize: 24, flex: 1 },
  button: { paddingHorizontal: 12, paddingVertical: 12, minHeight: 44, justifyContent: 'center' }, label: { color: '#ddd', fontSize: 15 }, accent: { color: '#bea6fb', fontSize: 15 }, muted: { color: '#a1a1ad', fontSize: 12 },
  search: { margin: 12, backgroundColor: '#2b2b34', color: '#eee', borderRadius: 10, padding: 13, fontSize: 16 }, controls: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 4 }, row: { flexDirection: 'row', alignItems: 'center', borderBottomWidth: 1, borderBottomColor: '#30303a' }, rowContent: { flex: 1, padding: 16 }, noteTitle: { color: '#e5e5eb', fontSize: 16, marginBottom: 6 }, empty: { color: '#a1a1ad', textAlign: 'center', padding: 28 }, move: { backgroundColor: '#303039', margin: 10, padding: 12, borderRadius: 10 },
})
