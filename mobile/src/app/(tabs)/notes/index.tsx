import { useRouter } from 'expo-router'
import { useEffect, useMemo, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { Alert, FlatList, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { buildNoteIndex, searchNotes, useTrashedNotes, useRestoreNote, useFiles } from '@notes-engine'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useCreateNote, useDeleteNote, useNotes, useUpdateNote } from '@/hooks/useNotes'
import Storage from 'expo-sqlite/kv-store'
import { NoteIcon, type NoteIconName } from '@/components/NoteIcon'
import { SyncStatusPill } from '@/components/SyncStatusPill'
import { noteFileRows, type NoteFileRow } from '../../../../../shared/notesEngine/src/noteFiles'

export function NotesBrowser({ onOpen, onClose, onOpenFile }: { onOpenFile?: (id: string) => void; onOpen?: (id: string, offset?: number) => void; onClose?: () => void }) {
  const router = useRouter()
  const { data: notes = [] } = useNotes()
  const { data: attachments = [] } = useFiles()
  const { data: trashed = [] } = useTrashedNotes()
  const create = useCreateNote(), update = useUpdateNote(), remove = useDeleteNote(), restore = useRestoreNote()
  const [query, setQuery] = useState('')
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set())
  useEffect(() => { void Storage.getItem('twozero.notes.collapsed').then(raw => { if (raw) setCollapsed(new Set(JSON.parse(raw))) }).catch(() => {}) }, [])
  const toggleFolder = (path: string) => setCollapsed(previous => { const next = new Set(previous); next.has(path) ? next.delete(path) : next.add(path); void Storage.setItem('twozero.notes.collapsed', JSON.stringify([...next])); return next })
  const open = (id: string, offset?: number) => onOpen ? onOpen(id, offset) : router.push({ pathname: '/notes/[id]', params: { id, ...(offset !== undefined ? { offset: String(offset) } : {}) } })
  const [searching, setSearching] = useState(false)
  const [bookmarks, setBookmarks] = useState(false)
  const [trash, setTrash] = useState(false)
  const [sort, setSort] = useState<'updated' | 'title' | 'created'>('title')
  useEffect(() => { void Storage.getItem('twozero.notes.sort').then(value => { if (value === 'updated' || value === 'title' || value === 'created') setSort(value) }).catch(() => {}) }, [])
  const [folder, setFolder] = useState('')
  const [moving, setMoving] = useState<string | null>(null)
  const [destination, setDestination] = useState('')
  const index = useMemo(() => buildNoteIndex(trash ? trashed : notes), [trash, trashed, notes])
  const results = searchNotes(index, query).filter(r => (!folder || r.note.title.startsWith(folder + '/')) && (!bookmarks || notes.find(n => n.id === r.note.id)?.isBookmarked)).sort((a, b) => {
    if (query) return b.score - a.score
    const first = (trash ? trashed : notes).find(n => n.id === a.note.id)!, second = (trash ? trashed : notes).find(n => n.id === b.note.id)!
    return Number(second.isBookmarked) - Number(first.isBookmarked) || (sort === 'title' ? first.title.localeCompare(second.title) : sort === 'created' ? second.createdAt.localeCompare(first.createdAt) : second.updatedAt.localeCompare(first.updatedAt))
  })
  const rows: NoteFileRow[] = searching || bookmarks || trash ? results.map(result => ({ kind: 'note', note: result.note, depth: 0 })) : noteFileRows(results.map(result => result.note), collapsed)
  const folders = [...new Set(notes.flatMap(n => n.title.includes('/') ? [n.title.slice(0, n.title.lastIndexOf('/'))] : []))]
  const createNote = () => create.mutate({ ...(folder ? { title: folder + '/Untitled' } : {}) }, { onSuccess: note => open(note.id) })
  const icon = (name: NoteIconName, label: string, onPress: () => void, active = false) => <TouchableOpacity accessibilityRole="button" accessibilityLabel={label} style={[styles.iconButton, active && { backgroundColor: '#333' }]} onPress={onPress}><NoteIcon name={name} size={20} color={active ? '#ddd' : '#aaa'} /></TouchableOpacity>
  return <SafeAreaView style={styles.container} edges={onClose ? [] : ['top']}>
    <View style={styles.header}>
      {icon('files', 'Files', () => { setSearching(false); setBookmarks(false); setQuery(''); setTrash(false) }, !searching && !bookmarks)}
      {icon('search', 'Search notes', () => setSearching(!searching), searching)}
      {icon('bookmark', 'Bookmarks', () => { setBookmarks(!bookmarks); setSearching(false) }, bookmarks)}
      <View style={{ flex: 1 }} />
      {onClose && icon('sidebar', 'Close files', onClose)}
      {icon('trash', trash ? 'Back to notes' : 'Trash', () => { setTrash(!trash); setFolder('') }, trash)}
    </View>
    <View style={styles.controls}>
      {icon('new', 'New note', createNote)}
      {icon('folder', 'New folder', () => { setMoving('new-folder'); setDestination(folder) })}
      {icon('sort', 'Sort notes', () => Alert.alert('Sort order', undefined, (['title', 'updated', 'created'] as const).map(value => ({ text: value === 'title' ? 'File name (A to Z)' : value === 'updated' ? 'Modified time' : 'Created time', onPress: () => { setSort(value); void Storage.setItem('twozero.notes.sort', value) } }))))}
      {icon('files', 'Folders', () => Alert.alert('Folders', undefined, [{ text: 'All folders', onPress: () => setFolder('') }, ...folders.map(f => ({ text: f, onPress: () => setFolder(f) })), { text: 'Cancel', style: 'cancel' }]))}
    </View>
    {searching && <TextInput autoFocus accessibilityLabel="Search notes" placeholder="Search..." placeholderTextColor="#999" value={query} onChangeText={setQuery} style={styles.search} />}
    {(folder || trash || bookmarks) && <Text style={styles.folderLabel}>{trash ? 'Trash' : bookmarks ? 'Bookmarks' : folder}</Text>}
    {moving && <View style={styles.move}><Text style={styles.label}>{moving === 'new-folder' ? 'Create a note in a new folder' : 'Move to folder'}</Text><TextInput autoFocus accessibilityLabel="Destination folder" placeholder="Projects/Ideas (empty for root)" placeholderTextColor="#999" value={destination} onChangeText={setDestination} style={styles.search} /><View style={styles.controls}><TouchableOpacity style={styles.button} onPress={() => { const path = destination.trim().replace(/^\/+|\/+$/g, ''); if (moving === 'new-folder') { if (!path) return; create.mutate({ title: path + '/Untitled' }, { onSuccess: note => open(note.id) }); setMoving(null); return }; const note = notes.find(n => n.id === moving); if (note) update.mutate({ id: moving, body: { title: (destination.trim() ? destination.trim().replace(/^\/+|\/+$/g, '') + '/' : '') + note.title.split('/').at(-1) } }); setMoving(null) }}><Text style={styles.accent}>{moving === 'new-folder' ? 'Create' : 'Move'}</Text></TouchableOpacity><TouchableOpacity style={styles.button} onPress={() => setMoving(null)}><Text style={styles.label}>Cancel</Text></TouchableOpacity></View></View>}
    <FlatList data={rows} keyExtractor={row => row.kind === 'folder' ? row.path : row.note.id} keyboardShouldPersistTaps="handled"
      renderItem={({ item: row }) => {
        if (row.kind === 'folder') return <TouchableOpacity accessibilityRole="button" accessibilityLabel={'Folder ' + row.path} accessibilityState={{ expanded: row.expanded }} style={[styles.row, { paddingLeft: 8 + row.depth * 18, gap: 10 }]} onPress={() => toggleFolder(row.path)}><Text style={styles.muted}>{row.expanded ? '⌄' : '›'}</Text><NoteIcon name="files" size={16} /><Text style={styles.noteTitle}>{row.name}</Text></TouchableOpacity>
        const result = results.find(result => result.note.id === row.note.id)!
        const note = (trash ? trashed : notes).find(n => n.id === result.note.id)!
        return <View style={[styles.row, { paddingLeft: row.depth * 18 }]}><TouchableOpacity style={styles.rowContent} disabled={trash} onPress={() => open(note.id, query ? result.offset : undefined)}>
          <Text style={styles.noteTitle} numberOfLines={2}>{note.title.split('/').at(-1)}</Text>
          {query ? <Text style={styles.muted} numberOfLines={2}>{result.excerpt}</Text> : null}
        </TouchableOpacity>
        <TouchableOpacity accessibilityLabel={trash ? 'Restore ' + note.title : 'Actions for ' + note.title} style={styles.button} onPress={() => trash ? restore.mutate(note.id) : Alert.alert(note.title, undefined, [
          { text: note.isBookmarked ? 'Remove bookmark' : 'Bookmark', onPress: () => update.mutate({ id: note.id, body: { is_bookmarked: !note.isBookmarked } }) },
          { text: 'Move to folder', onPress: () => { setMoving(note.id); setDestination(note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '') } },
          { text: 'Move to Trash', style: 'destructive', onPress: () => remove.mutate(note.id) }, { text: 'Cancel', style: 'cancel' },
        ])}><Text style={styles.accent}>{trash ? 'Restore' : '⋯'}</Text></TouchableOpacity></View>
      }}
      ListFooterComponent={!trash && !bookmarks ? <View><Text style={styles.folderLabel}>Attachments</Text>{attachments.filter(file => (file.mimeType.startsWith('image/') || file.mimeType === 'application/pdf') && (!searching || file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase()))).map(file => <TouchableOpacity key={file.id} accessibilityRole="button" accessibilityLabel={'Open attachment ' + file.name} style={styles.rowContent} onPress={() => onOpenFile ? onOpenFile(file.id) : router.push({ pathname: '/files/[id]', params: { id: file.id } })}><Text style={styles.noteTitle}>{file.mimeType === 'application/pdf' ? '▤ ' : '▧ '}{file.name}</Text><Text style={styles.muted}>{Math.ceil(file.sizeBytes / 1024)} KB</Text></TouchableOpacity>)}</View> : null}
      ListEmptyComponent={<Text style={styles.empty}>{query ? 'No matching notes' : trash ? 'Trash is empty' : 'Create your first note using the new note button.'}</Text>}
      contentContainerStyle={{ paddingBottom: 24, paddingHorizontal: 12 }} />
    <View style={styles.vault}><Text style={styles.vaultText}>TwoZero</Text><SyncStatusPill inline /></View>
  </SafeAreaView>
}
export default function NotesScreen() { return <ErrorBoundary FallbackComponent={ScreenErrorFallback}><NotesBrowser /></ErrorBoundary> }
const styles = StyleSheet.create({
  iconButton: { width: 44, height: 44, alignItems: 'center', justifyContent: 'center', borderRadius: 6 }, folderLabel: { color: '#bbb', fontSize: 13, padding: 16 }, vault: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', padding: 18, borderTopWidth: 1, borderColor: '#333' }, vaultText: { color: '#ddd', fontSize: 14, fontWeight: '500' },
  container: { flex: 1, backgroundColor: '#262626' }, header: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 12, paddingVertical: 4, borderBottomColor: '#303030', borderBottomWidth: 1 }, title: { color: '#eee', fontWeight: '700', fontSize: 24, flex: 1 },
  button: { paddingHorizontal: 12, paddingVertical: 12, minHeight: 44, justifyContent: 'center' }, label: { color: '#ddd', fontSize: 15 }, accent: { color: '#bea6fb', fontSize: 15 }, muted: { color: '#a1a1ad', fontSize: 12 },
  search: { margin: 12, backgroundColor: '#1e1e1e', color: '#eee', borderRadius: 10, padding: 13, fontSize: 16 }, controls: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', paddingHorizontal: 4 }, row: { flexDirection: 'row', alignItems: 'center', minHeight: 44 }, rowContent: { flex: 1, paddingHorizontal: 14, paddingVertical: 10 }, noteTitle: { color: '#dadada', fontSize: 16, marginBottom: 0 }, empty: { color: '#a1a1ad', textAlign: 'center', padding: 28 }, move: { backgroundColor: '#303039', margin: 10, padding: 12, borderRadius: 10 },
})
