import { Graph } from '@graph'
import { randomUUID } from 'expo-crypto'
import { useRouter } from 'expo-router'
import { useEffect, useMemo, useState } from 'react'
import { ErrorBoundary } from 'react-error-boundary'
import { ScrollView, StyleSheet, Text, TextInput, TouchableOpacity, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import Storage from 'expo-sqlite/kv-store'
import { useHnotes } from '@hnote-engine'
import { ScreenErrorFallback } from '@/components/ScreenErrorFallback'
import { useEvents } from '@/hooks/useEvents'
import { useHabits } from '@/hooks/useHabits'
import { useLinks } from '@/hooks/useLinks'
import { useNotes } from '@/hooks/useNotes'
import { useTodos } from '@/hooks/useTodos'
import {
  buildEntityGraph,
  parseSavedGraphs,
  routeForGraphNode,
  SAVED_GRAPHS_KEY,
  type GraphEntity,
  type SavedGraph,
} from '@/features/graph/data'

function GraphContent() {
  const router = useRouter()
  const [searchQuery, setSearchQuery] = useState('')
  const [savedGraphs, setSavedGraphs] = useState<SavedGraph[]>([])
  const [savedGraphsLoaded, setSavedGraphsLoaded] = useState(false)
  const { data: links = [] } = useLinks()
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()
  const { data: todos = [] } = useTodos()
  const { data: events = [] } = useEvents()
  const { data: habits = [] } = useHabits()

  useEffect(() => {
    let mounted = true
    Storage.getItem(SAVED_GRAPHS_KEY)
      .then((value) => {
        if (mounted) setSavedGraphs(parseSavedGraphs(value))
      })
      .catch((error) => console.warn('Failed to load saved graphs', error))
      .finally(() => {
        if (mounted) setSavedGraphsLoaded(true)
      })
    return () => {
      mounted = false
    }
  }, [])

  useEffect(() => {
    if (!savedGraphsLoaded) return
    Storage.setItem(SAVED_GRAPHS_KEY, JSON.stringify(savedGraphs)).catch((error) =>
      console.warn('Failed to save graphs', error),
    )
  }, [savedGraphs, savedGraphsLoaded])

  const graph = useMemo(() => {
    const entities: GraphEntity[] = [
      ...notes.map((note) => ({
        type: 'note' as const,
        id: note.id,
        label: note.content.slice(0, 60) || 'Empty note',
      })),
      ...hnotes.map((hnote) => ({
        type: 'hnote' as const,
        id: hnote.id,
        label: hnote.title ?? 'Untitled',
      })),
      ...todos.map((todo) => ({
        type: 'todo' as const,
        id: todo.id,
        label: todo.name || 'Untitled todo',
      })),
      ...events.map((event) => ({
        type: 'event' as const,
        id: event.id,
        label: event.name || 'Untitled event',
      })),
      ...habits.map((habit) => ({
        type: 'habit' as const,
        id: habit.id,
        label: habit.name || 'Untitled habit',
      })),
    ]
    return buildEntityGraph(entities, links)
  }, [events, habits, hnotes, links, notes, todos])

  function openNode(nodeId: string) {
    const route = routeForGraphNode(nodeId)
    if (route) router.push(route)
  }

  function createGraph() {
    setSavedGraphs((graphs) => [...graphs, { id: randomUUID(), name: 'Untitled graph' }])
  }

  function renameGraph(id: string, name: string) {
    setSavedGraphs((graphs) => graphs.map((graph) => (graph.id === id ? { ...graph, name } : graph)))
  }

  return (
    <SafeAreaView style={styles.container} edges={['top']}>
      <View style={styles.header}>
        <View>
          <Text style={styles.title}>Graph</Text>
          <Text style={styles.summary}>
            {graph.nodes.length} items · {graph.links.length} links
          </Text>
        </View>
        <TextInput
          accessibilityLabel="Search graph"
          value={searchQuery}
          onChangeText={setSearchQuery}
          placeholder="Search graph"
          placeholderTextColor="#525252"
          autoCorrect={false}
          style={styles.search}
        />
      </View>

      <View style={styles.savedGraphs}>
        <TouchableOpacity
          accessibilityRole="button"
          accessibilityLabel="Create graph"
          style={styles.newGraphButton}
          onPress={createGraph}
        >
          <Text style={styles.newGraphButtonText}>+ New graph</Text>
        </TouchableOpacity>
        <ScrollView
          horizontal
          keyboardShouldPersistTaps="handled"
          showsHorizontalScrollIndicator={false}
          contentContainerStyle={styles.savedGraphList}
        >
          {savedGraphs.map((savedGraph, index) => (
            <TextInput
              key={savedGraph.id}
              accessibilityLabel={`Graph name ${index + 1}`}
              value={savedGraph.name}
              onChangeText={(name) => renameGraph(savedGraph.id, name)}
              selectTextOnFocus
              style={styles.savedGraphName}
            />
          ))}
        </ScrollView>
      </View>

      {graph.nodes.length === 0 ? (
        <View style={styles.emptyContainer}>
          <Text style={styles.empty}>No linked items yet. Link items to see them in the graph.</Text>
        </View>
      ) : (
        <View style={styles.graph}>
          <Graph
            nodes={graph.nodes}
            links={graph.links}
            searchQuery={searchQuery}
            onNodeClick={openNode}
          />
        </View>
      )}
    </SafeAreaView>
  )
}

export default function GraphScreen() {
  return (
    <ErrorBoundary FallbackComponent={ScreenErrorFallback}>
      <GraphContent />
    </ErrorBoundary>
  )
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0a0a0a' },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    gap: 12,
    paddingHorizontal: 16,
    paddingVertical: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  title: { fontSize: 20, fontWeight: '600', color: '#e5e5e5' },
  summary: { marginTop: 2, fontSize: 11, color: '#737373' },
  search: {
    minWidth: 140,
    maxWidth: 240,
    flex: 1,
    borderRadius: 8,
    backgroundColor: '#262626',
    paddingHorizontal: 12,
    paddingVertical: 8,
    fontSize: 14,
    color: '#e5e5e5',
  },
  savedGraphs: {
    minHeight: 48,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    paddingHorizontal: 12,
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
  },
  newGraphButton: {
    borderRadius: 8,
    backgroundColor: '#262626',
    paddingHorizontal: 10,
    paddingVertical: 7,
  },
  newGraphButtonText: { fontSize: 13, fontWeight: '500', color: '#d4d4d4' },
  savedGraphList: { alignItems: 'center', gap: 8, paddingRight: 12 },
  savedGraphName: {
    minWidth: 120,
    borderRadius: 8,
    backgroundColor: '#171717',
    paddingHorizontal: 10,
    paddingVertical: 7,
    fontSize: 13,
    color: '#d4d4d4',
  },
  graph: { flex: 1 },
  emptyContainer: { flex: 1, alignItems: 'center', justifyContent: 'center', padding: 24 },
  empty: { textAlign: 'center', fontSize: 14, color: '#525252' },
})
