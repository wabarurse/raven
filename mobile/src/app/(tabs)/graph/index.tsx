import { NoteIcon } from '@/components/NoteIcon'
import { Graph } from '@graph'
import { buildGraph, normalizeGraphSettings, parseGraphViews, type GraphSettings, type SavedGraph } from '@graph/model'
import { randomUUID } from 'expo-crypto'
import { useFocusEffect, useRouter } from 'expo-router'
import { useCallback, useEffect, useMemo, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { Linking, Modal, Pressable, ScrollView, StyleSheet, Switch, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import Storage from 'expo-sqlite/kv-store'
import { useHnotes } from '@hnote-engine'
import { buildNoteIndex, noteAttachmentReferences, useFiles, useCreateNote } from '@notes-engine'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useEvents } from '@/hooks/useEvents'
import { useHabits } from '@/hooks/useHabits'
import { useLinks } from '@/hooks/useLinks'
import { useNotes } from '@/hooks/useNotes'
import { useTodos } from '@/hooks/useTodos'
import { routeForGraphNode } from '@/features/graph/data'

function GraphContent() {
  const router = useRouter()
  const [settings, setSettings] = useState(() => normalizeGraphSettings(null))
  const [saved, setSaved] = useState<SavedGraph[]>([])
  const [active, setActive] = useState<string | null>(null)
  const [loaded, setLoaded] = useState(false)
  const [controls, setControls] = useState(false)
  const [reset, setReset] = useState(0)
  const [focusPicker, setFocusPicker] = useState(false)
  const { data: links = [], isError: linksError } = useLinks({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [], isError: hnotesError } = useHnotes({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: todos = [], isError: todosError } = useTodos({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: events = [], isError: eventsError } = useEvents({ enabled: settings.scope === 'all', throwOnError: false })
  const { data: habits = [], isError: habitsError } = useHabits({ enabled: settings.scope === 'all', throwOnError: false })
  const create = useCreateNote()
  const { data: files = [] } = useFiles()
  const index = useMemo(() => buildNoteIndex(notes), [notes])
  const partial = settings.scope === 'all' && (linksError || hnotesError || todosError || eventsError || habitsError)
  useEffect(() => {
    let current = true
    void Promise.all([Storage.getItem('twozero.saved-graphs'), Storage.getItem('twozero.graph.settings')]).then(([views, state]) => {
      if (!current) return
      setSaved(parseGraphViews(views))
      try { setSettings(previous => previous.focus ? previous : normalizeGraphSettings(JSON.parse(state ?? 'null'))) } catch { /* defaults */ }
      setLoaded(true)
    })
    return () => { current = false }
  }, [])
  useFocusEffect(useCallback(() => {
    void Storage.getItem('twozero.graph.pending-focus').then(focus => {
      if (focus) { setSettings(previous => ({ ...previous, scope: 'notes', focus, orphans: true, query: '' })); void Storage.removeItem('twozero.graph.pending-focus') }
    })
  }, []))
  useEffect(() => { if (loaded) void Storage.setItem('twozero.saved-graphs', JSON.stringify(saved)) }, [loaded, saved])
  useEffect(() => { if (loaded) void Storage.setItem('twozero.graph.settings', JSON.stringify(settings)) }, [loaded, settings])
  const patch = (change: Partial<GraphSettings>) => {
    const next = { ...settings, ...change }
    setSettings(next)
    if (active) setSaved(views => views.map(view => view.id === active ? { ...view, settings: next } : view))
  }
  const graph = useMemo(() => buildGraph([
    ...files.map(file => ({ type: 'file', id: file.id, label: file.name })),
    ...notes.map(n => ({ type: 'note', id: n.id, label: n.title, tags: index.metadata.get(n.id)?.tags })),
    ...hnotes.map(n => ({ type: 'hnote', id: n.id, label: n.title ?? 'Untitled' })),
    ...todos.map(n => ({ type: 'todo', id: n.id, label: n.name || 'Untitled todo' })),
    ...events.map(n => ({ type: 'event', id: n.id, label: n.name || 'Untitled event' })),
    ...habits.map(n => ({ type: 'habit', id: n.id, label: n.name || 'Untitled habit' })),
  ], links, [...index.references, ...noteAttachmentReferences(notes, files)], settings), [files, notes, hnotes, todos, events, habits, links, index, settings])
  const open = (id: string) => {
    if (id.startsWith('tag:')) { patch({ query: id }); return }
    if (id.startsWith('missing:')) { create.mutate({ title: id.slice(8) }, { onSuccess: note => router.push('/notes/' + note.id) }); return }
    if (id.startsWith('file:')) { const file = files.find(file => file.id === id.slice(5)); if (file) void Linking.openURL(file.url); return }
    const route = routeForGraphNode(id)
    if (route) router.push(route)
  }
  const action = (label: string, onPress: () => void) => <TouchableOpacity key={label} accessibilityRole="button" style={styles.action} onPress={onPress}><Text style={styles.label}>{label}</Text></TouchableOpacity>
  const toggle = (key: 'orphans' | 'existingOnly' | 'incoming' | 'outgoing' | 'neighbors' | 'tags' | 'attachments' | 'arrows', label: string) => <View style={styles.row} key={key}><Text style={styles.label}>{label}</Text><Switch trackColor={{ false: '#444', true: '#8b5cf6' }} accessibilityLabel={label} value={settings[key]} onValueChange={value => patch({ [key]: value })} /></View>
  const adjust = (key: 'depth' | 'labels' | 'nodeSize' | 'linkWidth' | 'repel', label: string, min: number, max: number, step: number) => <View style={styles.row} key={key}><Text style={styles.label}>{label}: {Number(settings[key].toFixed(1))}</Text><View style={styles.inline}>{action('− ' + label, () => patch({ [key]: Math.max(min, settings[key] - step) }))}{action('+ ' + label, () => patch({ [key]: Math.min(max, settings[key] + step) }))}</View></View>
  return <SafeAreaView style={styles.container} edges={['top']}>
    {partial && <Text accessibilityRole="alert" style={styles.muted}>Some online items are unavailable. Local note links remain available.</Text>}
    <View style={styles.header}><TouchableOpacity accessibilityLabel="Back to notes" style={styles.iconButton} onPress={() => router.push('/(tabs)/notes')}><NoteIcon name="sidebar" /></TouchableOpacity><Text style={styles.graphTitle}>{settings.focus ? 'Local graph' : 'Graph view'}</Text><TouchableOpacity accessibilityLabel="Recenter" style={styles.iconButton} onPress={() => setReset(n => n + 1)}><NoteIcon name="recenter" /></TouchableOpacity><TouchableOpacity accessibilityLabel="Graph settings" style={styles.iconButton} onPress={() => setControls(true)}><NoteIcon name="settings" /></TouchableOpacity></View>
    {graph.nodes.length ? <Graph nodes={graph.nodes} links={graph.links} display={settings} resetToken={reset} onNodeClick={open} /> : <View style={styles.empty}><Text style={styles.muted}>{settings.scope === 'notes' || settings.query ? 'No notes match these graph filters.' : 'No linked items yet. Link items to see them in the graph.'}</Text></View>}
    <Modal visible={controls} transparent animationType="slide" onRequestClose={() => setControls(false)}>
      <Pressable style={styles.backdrop} onPress={() => setControls(false)}><Pressable style={styles.sheet} onPress={e => e.stopPropagation()}>
        <View style={styles.header}><Text style={[styles.title, { flex: 1 }]}>Graph settings</Text>{action('Done', () => setControls(false))}</View>
        <ScrollView keyboardShouldPersistTaps="handled">
          <Text style={styles.section}>Filters</Text>
          <TextInput accessibilityLabel="Search graph" placeholder="Search files..." placeholderTextColor="#999" value={settings.query} onChangeText={query => patch({ query })} style={styles.search} />
          <View style={styles.inline}>{action('All TwoZero items', () => patch({ scope: 'all', focus: '', orphans: false }))}{action('Notes only', () => patch({ scope: 'notes', orphans: true }))}</View>
          {action(settings.focus ? 'Focus: ' + (notes.find(n => 'note:' + n.id === settings.focus)?.title ?? 'Note') : 'Choose local graph focus', () => setFocusPicker(!focusPicker))}
          {settings.focus && action('Global graph', () => patch({ focus: '' }))}
          {focusPicker && notes.map(note => action(note.title, () => { patch({ scope: 'notes', focus: 'note:' + note.id, orphans: true }); setFocusPicker(false) }))}
          {settings.focus && <>{adjust('depth', 'Depth', 1, 5, 1)}{toggle('incoming', 'Incoming links')}{toggle('outgoing', 'Outgoing links')}{toggle('neighbors', 'Neighbor links')}</>}
          {toggle('orphans', 'Orphans')}{toggle('existingOnly', 'Existing notes only')}{toggle('tags', 'Tags')}{toggle('attachments', 'Attachments')}
          <Text style={styles.section}>Groups</Text>
          {settings.groups.map((group, i) => <View key={i} style={styles.group}>
            <TextInput accessibilityLabel={'Group query ' + (i + 1)} value={group.query} placeholder="Name or tag:topic" placeholderTextColor="#888" style={styles.search} onChangeText={query => patch({ groups: settings.groups.map((g, j) => i === j ? { ...g, query } : g) })} />
            <View style={styles.inline}>{['#a78bfa', '#60a5fa', '#4ade80', '#f472b6', '#fb923c'].map(color => <TouchableOpacity accessibilityLabel={'Group color ' + color} key={color} onPress={() => patch({ groups: settings.groups.map((g, j) => i === j ? { ...g, color } : g) })} style={{ width: 44, height: 44, backgroundColor: color, margin: 4, borderRadius: 22, borderWidth: group.color === color ? 3 : 0, borderColor: '#fff' }} />)}</View>
            {action('Remove group ' + (i + 1), () => patch({ groups: settings.groups.filter((_, j) => i !== j) }))}
          </View>)}
          {action('Add group', () => patch({ groups: [...settings.groups, { query: '', color: '#a78bfa' }] }))}
          <Text style={styles.section}>Display</Text>{toggle('arrows', 'Arrows')}{adjust('labels', 'Labels', 0, 2, .25)}{adjust('nodeSize', 'Size', .5, 3, .25)}{adjust('linkWidth', 'Links', .5, 5, .5)}
          <Text style={styles.section}>Forces</Text>{adjust('repel', 'Repulsion', 20, 800, 40)}
          <Text style={styles.section}>Saved views</Text>
    <ScrollView horizontal style={{ flexGrow: 0 }} contentContainerStyle={styles.saved}>
      {action('+ New graph', () => { const id = randomUUID(); setSaved(views => [...views, { id, name: 'Untitled graph', settings: JSON.parse(JSON.stringify(settings)) }]); setActive(id) })}
      {saved.map((view, i) => <View key={view.id} style={[styles.savedView, active === view.id && { borderColor: '#b29ae9' }]}>
        <TextInput accessibilityLabel={'Graph name ' + (i + 1)} value={view.name} onChangeText={name => setSaved(views => views.map(v => v.id === view.id ? { ...v, name } : v))} style={styles.savedName} />
        {action('Open', () => { setActive(view.id); setSettings(view.settings); setReset(n => n + 1) })}
      </View>)}
    </ScrollView>
          {active && action('Remove current saved view', () => { setSaved(views => views.filter(v => v.id !== active)); setActive(null) })}
        </ScrollView>
      </Pressable></Pressable>
    </Modal>
  </SafeAreaView>
}
export default function GraphScreen() { return <ErrorBoundary FallbackComponent={ScreenErrorFallback}><GraphContent /></ErrorBoundary> }
const styles = StyleSheet.create({
  iconButton: { width: 44, height: 44, justifyContent: 'center', alignItems: 'center' }, graphTitle: { flex: 1, textAlign: 'center', color: '#dadada', fontSize: 14, fontWeight: '500' },
  container: { flex: 1, backgroundColor: '#1e1e1e' }, header: { flexDirection: 'row', alignItems: 'center', paddingHorizontal: 8, paddingVertical: 2 }, title: { fontSize: 16, color: '#eee', fontWeight: '600' }, label: { color: '#d4d4dd', fontSize: 14 }, muted: { color: '#9595a2', fontSize: 12 }, action: { minHeight: 44, paddingHorizontal: 10, paddingVertical: 12, justifyContent: 'center' },
  search: { marginHorizontal: 12, marginBottom: 8, backgroundColor: '#333333', borderRadius: 8, padding: 12, color: '#eee', fontSize: 15 }, saved: { paddingHorizontal: 6, gap: 6, paddingBottom: 6, alignItems: 'center' }, savedView: { borderWidth: 1, borderColor: '#333', borderRadius: 8, flexDirection: 'row', alignItems: 'center' }, savedName: { width: 130, color: '#ddd', padding: 10 }, empty: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 25 },
  backdrop: { flex: 1, backgroundColor: 'rgba(0,0,0,.6)', justifyContent: 'flex-end' }, sheet: { maxHeight: '85%', backgroundColor: '#262626', borderTopLeftRadius: 20, borderTopRightRadius: 20, paddingBottom: 24 }, section: { color: '#baa3ef', padding: 14, fontWeight: '600' }, row: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingHorizontal: 14, minHeight: 48 }, inline: { flexDirection: 'row', flexWrap: 'wrap', alignItems: 'center' }, group: { borderBottomColor: '#35353d', borderBottomWidth: 1, paddingVertical: 8 },
})
