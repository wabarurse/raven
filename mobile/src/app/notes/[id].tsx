import { Stack, useLocalSearchParams, useRouter } from 'expo-router'
import { ErrorBoundary } from 'react-error-boundary'
import { ActivityIndicator, Alert, Keyboard, KeyboardAvoidingView, Modal, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView, useSafeAreaInsets } from 'react-native-safe-area-context'
import { useEffect, useMemo, useRef, useState } from 'react'
import Storage from 'expo-sqlite/kv-store'
import * as ImagePicker from 'expo-image-picker'
import * as DocumentPicker from 'expo-document-picker'
import Constants from 'expo-constants'
import { buildNoteIndex, noteExcerpt, quickSwitchNotes, useCreateNote, useNotes, useUploadFile, useFiles, attachmentMarkdown } from '@notes-engine'
import type { NoteMode } from '../../../../shared/notesEngine/src/editorBridge'
import { LinkPicker } from '@/components/LinkPicker'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useDeleteNote, useNote, useUpdateNote } from '@/hooks/useNotes'
import { NotesEngine, type MobileEditorHandle } from '@/components/NotesEngine'
import { useNotesWorkspace } from '@/lib/notesWorkspace'
import { routeForGraphNode } from '@/features/graph/data'
import { NOTES_BUILD_ID } from '@/generated/notesHtml'
import { NoteIcon, type NoteIconName } from '@/components/NoteIcon'
import { MobileNoteToolbar } from '@/components/MobileNoteToolbar'
import { NotesBrowser } from '../(tabs)/notes'
import { syncNow } from '@notes-engine'

function NoteEditorContent() {
  const { id, offset } = useLocalSearchParams<{ id: string; offset?: string }>()
  const router = useRouter()
  const insets = useSafeAreaInsets()
  const [keyboardVisible, setKeyboardVisible] = useState(false)
  const [editing, setEditing] = useState(false)
  const handle = useRef<MobileEditorHandle | null>(null)
  useEffect(() => {
    const show = Keyboard.addListener(Platform.OS === 'ios' ? 'keyboardWillShow' : 'keyboardDidShow', () => setKeyboardVisible(true))
    // iOS also emits hide events when a hardware keyboard takes over. They
    // describe layout only; blurring here would immediately cancel editing.
    const hide = Keyboard.addListener(Platform.OS === 'ios' ? 'keyboardWillHide' : 'keyboardDidHide', () => setKeyboardVisible(false))
    return () => { show.remove(); hide.remove() }
  }, [])
  const { data: note, isLoading } = useNote(id)
  const { data: notes = [] } = useNotes()
  const { data: attachments = [] } = useFiles()
  const createNote = useCreateNote()
  const deleteNote = useDeleteNote(), updateNote = useUpdateNote(), upload = useUploadFile()
  const { workspace, visit, travel, close } = useNotesWorkspace()
  const [linkPickerOpen, setLinkPickerOpen] = useState(false)
  const [panel, setPanel] = useState<'menu' | 'outline' | 'switcher' | 'files' | 'tabs' | 'attachments' | 'attach' | null>(null)
  const dismissKeyboard = () => { handle.current?.blur(); Keyboard.dismiss(); setEditing(false) }
  useEffect(() => { if (panel) dismissKeyboard() }, [panel])
  const [mode, setMode] = useState<NoteMode>('live')
  const [theme, setTheme] = useState<'dark' | 'light'>('dark')
  const [query, setQuery] = useState('')
  const [error, setError] = useState('')
  const index = useMemo(() => buildNoteIndex(notes), [notes])
  useEffect(() => {
    let current = true
    handle.current = null; setEditing(false); setMode('live'); void visit(id)
    void Storage.getItem('twozero.notes.mode.' + id).then(value => { if (current && (value === 'live' || value === 'source' || value === 'read')) setMode(value) }).catch(() => {})
    void Storage.getItem('twozero.notes.theme').then(value => { if (current) setTheme(value === 'light' ? 'light' : 'dark') }).catch(() => {})
    return () => { current = false }
  }, [id])
  const changeMode = (next: NoteMode) => { if (next === 'read') dismissKeyboard(); setMode(next); void Storage.setItem('twozero.notes.mode.' + id, next) }
  const navigate = async (noteId: string, at?: number) => {
    await handle.current?.flush()
    setPanel(null)
    if (noteId === id) { if (at !== undefined) handle.current?.jump(at); return }
    router.push({ pathname: '/notes/[id]', params: { id: noteId, ...(at !== undefined ? { offset: String(at) } : {}) } })
  }
  const newNote = async () => { try { const note = await createNote.mutateAsync({ title: query.trim() || undefined }); await navigate(note.id) } catch { setError('Could not create note. Please retry.') } }
  const back = async () => { await handle.current?.flush(); router.replace('/(tabs)/notes') }
  const graph = async () => { await handle.current?.flush(); await Storage.setItem('twozero.graph.pending-focus', 'note:' + id); router.push('/(tabs)/graph') }
  const travelTo = async (direction: 'back' | 'forward') => { await handle.current?.flush(); const next = travel(direction); if (next) router.replace({ pathname: '/notes/[id]', params: { id: next } }) }
  const [attaching, setAttaching] = useState(false)
  const [retryAttachment, setRetryAttachment] = useState<'photo' | 'file' | null>(null)
  const pendingAction = useRef<(() => void) | null>(null)
  const runPending = () => { const action = pendingAction.current; pendingAction.current = null; action?.() }
  const dismissThen = (action: () => void) => { if (panel === null) action(); else { pendingAction.current = action; setPanel(null) } }
  useEffect(() => {
    // Android uses an unanimated menu; run after its hidden state is committed.
    if (Platform.OS !== 'ios' && panel === null) { const frame = requestAnimationFrame(runPending); return () => cancelAnimationFrame(frame) }
  }, [panel])
  const currentNote = useRef(id); currentNote.current = id
  const alive = useRef(true)
  useEffect(() => () => { alive.current = false; pendingAction.current = null }, [])
  async function importAttachment(kind: 'photo' | 'file') {
    if (attaching) return
    const noteId = id
    setAttaching(true); setError(''); setRetryAttachment(null)
    try {
      const result = kind === 'photo'
        ? await ImagePicker.launchImageLibraryAsync({ mediaTypes: ['images'], quality: 1, allowsMultipleSelection: true, preferredAssetRepresentationMode: ImagePicker.UIImagePickerPreferredAssetRepresentationMode.Compatible })
        : await DocumentPicker.getDocumentAsync({ type: ['application/pdf', 'image/*'], copyToCacheDirectory: true, multiple: true })
      if (result.canceled) return
      const markdown: string[] = [], failures: string[] = []
      for (const asset of result.assets) {
        const name = 'name' in asset ? asset.name : asset.fileName ?? 'photo.jpg'
        try {
          const file = await upload.mutateAsync({ uri: asset.uri, name, type: asset.mimeType ?? (/\.pdf$/i.test(name) ? 'application/pdf' : 'image/jpeg') } as unknown as File)
          markdown.push(attachmentMarkdown(file))
        } catch { failures.push(name) }
      }
      if (!alive.current) return
      if (currentNote.current === noteId && markdown.length) handle.current?.insert('\n' + markdown.join('\n\n') + '\n')
      if (failures.length) { setError('Could not import: ' + failures.join(', ') + '. Retry to select these files again.'); setRetryAttachment(kind) }
    } catch (error) { if (alive.current) { setError(error instanceof Error ? error.message : 'Could not attach the file. Please retry.'); setRetryAttachment(kind) } }
    finally { if (alive.current) setAttaching(false) }
  }
  const attach = (kind: 'photo' | 'file') => dismissThen(() => { void importAttachment(kind) })
  const icon = (name: NoteIconName, label: string, onPress: () => void, disabled = false) => <TouchableOpacity key={label} accessibilityRole="button" accessibilityLabel={label} disabled={disabled} style={[styles.iconButton, disabled && { opacity: .3 }]} onPress={onPress}><NoteIcon name={name} /></TouchableOpacity>
  const action = (label: string, onPress: () => void, disabled = false) => <TouchableOpacity key={label} accessibilityRole="button" accessibilityLabel={label === '←' ? 'Back' : label === '→' ? 'Forward' : label === '⌕' ? 'Quick switcher' : label === '⋯' ? 'Note actions' : label} disabled={disabled} style={[styles.action, disabled && { opacity: .35 }]} onPress={onPress}><Text style={styles.label}>{label}</Text></TouchableOpacity>
  if (isLoading) return <ActivityIndicator color="#a78bfa" style={{ flex: 1 }} />
  if (!note) return <View style={styles.center}><Text style={styles.label}>This note is in Trash or is unavailable.</Text>{action('Back to notes', () => router.replace('/(tabs)/notes'))}</View>
  return <SafeAreaView style={[styles.container, theme === 'light' && { backgroundColor: '#fff' }]} edges={keyboardVisible ? ['top'] : ['top', 'bottom']}>
    <Stack.Screen options={{ headerShown: false }} />
    <KeyboardAvoidingView style={{ flex: 1 }} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
      <View style={styles.header}>
        {icon('sidebar', 'Note files', () => setPanel('files'))}
        <TouchableOpacity style={styles.headerTitle} onPress={() => { setQuery(''); setPanel('switcher') }}><Text numberOfLines={1} style={styles.headerTitleText}>{note.title.split('/').at(-1)}</Text></TouchableOpacity>
        {editing ? <TouchableOpacity accessibilityLabel="Dismiss keyboard" style={styles.action} onPress={dismissKeyboard}><Text style={styles.label}>Done</Text></TouchableOpacity> : icon(mode === 'read' ? 'edit' : 'read', mode === 'read' ? 'Edit note' : 'Reading view', () => changeMode(mode === 'read' ? 'live' : 'read'))}
        {icon('more', 'Note actions', () => setPanel('menu'))}
      </View>
      {error && <Text accessibilityRole="alert" style={styles.error}>{error}</Text>}{retryAttachment && action('Retry attachment', () => attach(retryAttachment))}{attaching && <Text accessibilityRole="progressbar" style={styles.muted}>Importing attachments…</Text>}
      <NotesEngine noteId={id} title={note.title} initialContent={note.content} mode={mode} theme={theme} onModeChange={changeMode} onNavigate={(next, at) => void navigate(next, at)}
        onEditingChange={setEditing}
        onQuickSwitch={() => { setQuery(''); setPanel('switcher') }}
        onEntityNavigate={(type, noteId) => { const route = routeForGraphNode(type + ':' + noteId); if (route) router.push(route) }}
        onReady={editor => { handle.current = editor; if (offset && Number.isFinite(Number(offset))) editor.jump(Number(offset)) }} />
      {editing && <MobileNoteToolbar theme={theme} onCommand={name => handle.current?.command(name)} onAttach={() => setPanel('attach')} onDismiss={dismissKeyboard} />}
      {!editing && !keyboardVisible && <View accessibilityLabel="Note navigation" style={styles.bottom}>
        {icon('back', 'Back', () => void travelTo('back'), !workspace.back.length)}
        {icon('forward', 'Forward', () => void travelTo('forward'), !workspace.forward.length)}
        {icon('search', 'Quick switcher', () => { setQuery(''); setPanel('switcher') })}
        {icon('new', 'New note', () => { setQuery(''); void createNote.mutateAsync({}).then(note => navigate(note.id)).catch(() => setError('Could not create note.')) })}
        <TouchableOpacity accessibilityRole="button" accessibilityLabel={'Open tabs, ' + workspace.tabs.length} style={styles.iconButton} onPress={() => setPanel('tabs')}><View style={styles.tabCount}><Text style={styles.tabCountText}>{workspace.tabs.length}</Text></View></TouchableOpacity>
        {icon('outline', 'Outline and links', () => setPanel('outline'))}
      </View>}
      {linkPickerOpen && <LinkPicker entityType="note" entityId={id} onClose={() => setLinkPickerOpen(false)} />}
      <Modal visible={panel !== null} transparent animationType={Platform.OS === 'ios' ? 'slide' : 'none'} onDismiss={runPending} onRequestClose={() => setPanel(null)}>
        <Pressable style={[styles.backdrop, panel === 'files' && { justifyContent: 'flex-start', alignItems: 'flex-start' }]} onPress={() => setPanel(null)}><Pressable style={panel === 'files' ? [styles.filesDrawer, { paddingTop: insets.top, paddingBottom: insets.bottom }] : styles.sheet} onPress={e => e.stopPropagation()}>
          {panel === 'files' ? <NotesBrowser onOpenFile={fileId => { void handle.current?.flush().then(() => { setPanel(null); router.push({ pathname: '/files/[id]', params: { id: fileId } }) }) }} onOpen={(next, at) => void navigate(next, at)} onClose={() => setPanel(null)} /> : <>
          <View style={styles.sheetHeader}><Text style={styles.sheetTitle}>{panel === 'outline' ? 'Outline & links' : panel === 'switcher' ? 'Find or switch notes' : panel === 'tabs' ? 'Open tabs' : panel === 'attachments' ? 'Reuse attachment' : panel === 'attach' ? 'Attach to note' : 'Note actions'}</Text>{action('Done', () => setPanel(null))}</View>
          <ScrollView keyboardShouldPersistTaps="handled">
            {panel === 'attach' && <>
              {action('Photo', () => attach('photo'), attaching)}
              {action('File', () => attach('file'), attaching)}
              {action('Reuse attachment', () => { setQuery(''); setPanel('attachments') })}
            </>}
            {panel === 'menu' && <>
              {(['live', 'source', 'read'] as const).map(value => action(value === 'live' ? 'Live preview' : value === 'source' ? 'Source mode' : 'Reading view', () => { changeMode(value); setPanel(null) }))}
              {action('All features', () => void back())}
              {action('Sync now', () => { setPanel(null); void handle.current?.flush().then(() => syncNow()) })}
              {action('Find in note', () => { setPanel(null); handle.current?.command('find') })}
              {action('Photo', () => void attach('photo'), mode === 'read' || attaching)}{action('File', () => void attach('file'), mode === 'read' || attaching)}
              {action('Reuse attachment', () => { setQuery(''); setPanel('attachments') }, mode === 'read')}
              {action('Export PDF', () => dismissThen(() => handle.current?.exportPdf()))}
              {action('Local graph', () => void graph())}
              {action('Related items', () => { setPanel(null); setLinkPickerOpen(true) })}
              {action(note.isBookmarked ? 'Remove bookmark' : 'Bookmark note', () => updateNote.mutate({ id, body: { is_bookmarked: !note.isBookmarked } }))}
              {action(theme === 'dark' ? 'Light theme' : 'Dark theme', () => { const next = theme === 'dark' ? 'light' : 'dark'; setTheme(next); void Storage.setItem('twozero.notes.theme', next); setPanel(null) })}
              {action('Close this tab', () => { const next = close(id); if (next) router.replace({ pathname: '/notes/[id]', params: { id: next } }); else router.replace('/(tabs)/notes') })}
              {action('Move to Trash', () => Alert.alert('Move note to Trash?', 'You can restore it from the Notes list.', [{ text: 'Cancel', style: 'cancel' }, { text: 'Move to Trash', style: 'destructive', onPress: async () => { await handle.current?.flush(); await deleteNote.mutateAsync(id); close(id); router.replace('/(tabs)/notes') } }]))}
              <Text style={styles.build}>TwoZero {Constants.nativeAppVersion ?? 'development'} ({Constants.nativeBuildVersion ?? 'dev'}) · editor {NOTES_BUILD_ID}</Text>
            </>}
            {panel === 'attachments' && <>
              <TextInput accessibilityLabel="Search attachments" placeholder="Search attachments…" placeholderTextColor="#888" value={query} onChangeText={setQuery} style={styles.search} />
              {attachments.filter(file => (file.mimeType.startsWith('image/') || file.mimeType === 'application/pdf') && file.name.toLocaleLowerCase().includes(query.toLocaleLowerCase())).map(file => action(file.name, () => dismissThen(() => handle.current?.insert('\n' + attachmentMarkdown(file) + '\n'))))}
              {!attachments.length && <Text style={styles.excerpt}>Import a photo or PDF first.</Text>}
            </>}
            {panel === 'tabs' && <>
              {workspace.tabs.map(tabId => notes.find(n => n.id === tabId)).filter(n => !!n).map(n => <View key={n.id} style={[styles.tabCard, n.id === id && { borderColor: '#a88bfa' }]}><TouchableOpacity style={{ flex: 1, padding: 16 }} onPress={() => void navigate(n.id)} accessibilityLabel={'Open ' + n.title}><Text style={styles.label}>{n.title.split('/').at(-1)}</Text><Text numberOfLines={3} style={styles.muted}>{n.content.slice(0, 160) || 'Empty note'}</Text></TouchableOpacity><TouchableOpacity style={styles.action} accessibilityLabel={'Close ' + n.title} onPress={async () => { await handle.current?.flush(); const next = close(n.id); if (n.id === id) { if (next) router.replace({ pathname: '/notes/[id]', params: { id: next } }); else router.replace('/(tabs)/notes') } }}><Text style={styles.label}>×</Text></TouchableOpacity></View>)}
              {action('New note', () => { setQuery(''); void createNote.mutateAsync({}).then(note => navigate(note.id)).catch(() => setError('Could not create note.')) })}
            </>}
            {panel === 'switcher' && <>
              <TextInput autoFocus accessibilityLabel="Find a note" placeholder="Find a note…" placeholderTextColor="#888" value={query} onChangeText={setQuery} style={styles.search} />
              {action(query.trim() ? 'Create “' + query.trim() + '”' : 'New note', () => void newNote())}
              {quickSwitchNotes(index, query).map(n => <TouchableOpacity key={n.id} style={styles.action} onPress={() => void navigate(n.id)}><Text style={styles.label}>{n.title}</Text><Text style={styles.muted}>{workspace.tabs.includes(n.id) ? 'Open' : 'Note'}</Text></TouchableOpacity>)}
            </>}
            {panel === 'outline' && <>
              <Text style={styles.section}>Outline</Text>
              {(index.metadata.get(id)?.headings ?? []).map(heading => <TouchableOpacity key={heading.from} style={[styles.action, { paddingLeft: 16 + (heading.level - 1) * 12 }]} onPress={() => { setPanel(null); handle.current?.jump(heading.from) }}><Text style={styles.label}>{heading.title}</Text></TouchableOpacity>)}
              <Text style={styles.section}>Tags and aliases</Text><Text style={styles.excerpt}>{[...(index.metadata.get(id)?.tags.map(t => '#' + t) ?? []), ...(index.metadata.get(id)?.aliases ?? [])].join(' · ') || 'None'}</Text>
              {(['Backlinks', 'Outgoing links'] as const).map(label => <View key={label}><Text style={styles.section}>{label}</Text>
                {index.references.filter(ref => label === 'Backlinks' ? ref.targetId === id : ref.sourceId === id).map((ref, i) => {
                  const target = label === 'Backlinks' ? ref.sourceId : ref.targetId
                  const targetNote = notes.find(n => n.id === target)
                  return <TouchableOpacity key={i} disabled={!target} style={styles.action} onPress={() => target && void navigate(target, label === 'Backlinks' ? ref.from : ref.destination)}><Text style={styles.label}>{targetNote?.title ?? ref.target}</Text><Text style={styles.excerpt}>{noteExcerpt(notes.find(n => n.id === ref.sourceId)?.content ?? '', ref.from)}</Text></TouchableOpacity>
                })}</View>)}
              <Text style={styles.section}>Unlinked mentions</Text>
              {notes.filter(n => n.id !== id && n.content.toLocaleLowerCase().includes(note.title.toLocaleLowerCase()) && !index.references.some(ref => ref.sourceId === n.id && ref.targetId === id)).map(n => action(n.title, () => void navigate(n.id, n.content.toLocaleLowerCase().indexOf(note.title.toLocaleLowerCase()))))}
              {action('Open local graph', () => void graph())}
            </>}
          </ScrollView></>}
        </Pressable></Pressable>
      </Modal>
    </KeyboardAvoidingView>
  </SafeAreaView>
}
export default function NoteEditorScreen() { return <ErrorBoundary FallbackComponent={ScreenErrorFallback}><NoteEditorContent /></ErrorBoundary> }
const styles = StyleSheet.create({
  filesDrawer: { width: '85%', maxWidth: 380, height: '100%', backgroundColor: '#262626' }, tabCard: { flexDirection: 'row', margin: 10, borderWidth: 1, borderColor: '#444', borderRadius: 8, backgroundColor: '#1e1e1e' },
  iconButton: { minWidth: 44, height: 44, alignItems: 'center', justifyContent: 'center' }, headerTitle: { flex: 1, paddingHorizontal: 4 }, headerTitleText: { color: '#dadada', fontSize: 14, textAlign: 'center', fontWeight: '500' }, tabCount: { width: 22, height: 22, borderWidth: 1.6, borderColor: '#aaa', borderRadius: 4, alignItems: 'center', justifyContent: 'center' }, tabCountText: { fontSize: 12, color: '#ccc' },
  container: { flex: 1, backgroundColor: '#1e1e1e' }, center: { flex: 1, alignItems: 'center', justifyContent: 'center', backgroundColor: '#1e1e1e' },
  header: { flexDirection: 'row', alignItems: 'center', borderBottomWidth: 1, borderBottomColor: '#303030', backgroundColor: '#1e1e1e' },
  bottom: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-around', backgroundColor: '#303030', borderRadius: 26, marginHorizontal: 24, marginTop: 4, marginBottom: 8, paddingHorizontal: 4 },
  action: { paddingHorizontal: 14, paddingVertical: 12, minHeight: 44, justifyContent: 'center' }, label: { color: '#dadada', fontSize: 15 }, title: { color: '#dadada', fontSize: 26, fontWeight: '700', paddingHorizontal: 24, paddingTop: 30, paddingBottom: 14 },
  backdrop: { flex: 1, backgroundColor: 'rgba(0,0,0,.6)', justifyContent: 'flex-end' }, sheet: { maxHeight: '85%', backgroundColor: '#262626', borderTopLeftRadius: 20, borderTopRightRadius: 20, paddingBottom: 24 }, sheetHeader: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingLeft: 16 }, sheetTitle: { color: '#eee', fontSize: 18, fontWeight: '600' },
  search: { color: '#eee', borderRadius: 10, backgroundColor: '#333333', margin: 12, padding: 14, fontSize: 16 }, section: { color: '#b4a3dc', fontWeight: '600', padding: 14 }, excerpt: { color: '#9999a8', paddingHorizontal: 14, paddingBottom: 8, fontSize: 13 }, muted: { color: '#9292a0', fontSize: 12 }, build: { color: '#9292a0', padding: 16, fontSize: 11 }, error: { padding: 12, color: '#fca5a5' },
})
