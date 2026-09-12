import { usePathname, useRouter } from 'expo-router'
import { useMemo, useState } from 'react'
import {
  FlatList,
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native'
import { useSafeAreaInsets } from 'react-native-safe-area-context'
import { useHnotes } from '@hnote-engine'
import { useNotes } from '@/hooks/useNotes'
import { useTodos } from '@/hooks/useTodos'
import { useEvents } from '@/hooks/useEvents'
import { useHabits } from '@/hooks/useHabits'
import type { EntityType } from '@/lib/api/types'

const TYPE_LABEL: Partial<Record<EntityType, string>> = {
  note: 'Note',
  hnote: 'Handwritten',
  todo: 'Todo',
  event: 'Event',
  habit: 'Habit',
}

// file/email have no dedicated screen yet, so they're absent from the routes.
const ROUTE_FOR_ENTITY: Partial<Record<EntityType, string>> = {
  note: '/notes',
  hnote: '/hnotes',
  todo: '/todos',
  event: '/events',
  habit: '/habits',
}

// Entities the global spotlight can find and jump to. Mirrors the LinkPicker's
// searchable set — extend both as more feature screens (files, emails) land.
function useSearchableEntities() {
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()
  const { data: todos = [] } = useTodos()
  const { data: events = [] } = useEvents()
  const { data: habits = [] } = useHabits()
  return useMemo(
    () => [
      { type: 'note' as const, items: notes.map((n) => ({ id: n.id, label: n.title })) },
      { type: 'hnote' as const, items: hnotes.map((h) => ({ id: h.id, label: h.title ?? 'Untitled' })) },
      { type: 'todo' as const, items: todos.map((t) => ({ id: t.id, label: t.name || 'Untitled todo' })) },
      { type: 'event' as const, items: events.map((e) => ({ id: e.id, label: e.name || 'Untitled event' })) },
      { type: 'habit' as const, items: habits.map((h) => ({ id: h.id, label: h.name || 'Untitled habit' })) },
    ],
    [notes, hnotes, todos, events, habits],
  )
}

function SpotlightModal({ onClose }: { onClose: () => void }) {
  const router = useRouter()
  const [query, setQuery] = useState('')
  const searchable = useSearchableEntities()

  const results = useMemo(() => {
    const q = query.trim().toLowerCase()
    return searchable
      .flatMap(({ type, items }) => items.map((item) => ({ type, ...item })))
      .filter((r) => (q ? r.label.toLowerCase().includes(q) : true))
      .slice(0, 50)
  }, [searchable, query])

  function handleOpen(type: EntityType, id: string) {
    const route = ROUTE_FOR_ENTITY[type]
    if (!route) return
    onClose()
    router.push(`${route}/${id}`)
  }

  return (
    <Modal visible transparent animationType="fade" onRequestClose={onClose}>
      <KeyboardAvoidingView
        style={styles.backdrop}
        behavior={Platform.OS === 'ios' ? 'padding' : undefined}
      >
        <Pressable style={styles.backdropPressable} onPress={onClose}>
          <Pressable style={styles.panel} onPress={(e) => e.stopPropagation()}>
            <View style={styles.searchRow}>
              <TextInput
                autoFocus
                value={query}
                onChangeText={setQuery}
                placeholder="Search notes, handwritten notes, todos, events, habits..."
                placeholderTextColor="#525252"
                style={styles.searchInput}
              />
            </View>

            <FlatList
              data={results}
              keyExtractor={(item) => `${item.type}-${item.id}`}
              keyboardShouldPersistTaps="handled"
              style={styles.resultsList}
              contentContainerStyle={results.length === 0 ? styles.resultsEmptyContainer : undefined}
              ListEmptyComponent={<Text style={styles.emptyText}>No matches</Text>}
              renderItem={({ item }) => (
                <TouchableOpacity style={styles.resultRow} onPress={() => handleOpen(item.type, item.id)}>
                  <Text style={styles.resultLabel} numberOfLines={1}>
                    {item.label}
                  </Text>
                  <Text style={styles.resultType}>{TYPE_LABEL[item.type] ?? item.type}</Text>
                </TouchableOpacity>
              )}
            />
          </Pressable>
        </Pressable>
      </KeyboardAvoidingView>
    </Modal>
  )
}

/**
 * Global spotlight search (WAB-9). A floating button pinned above the tab bar
 * opens a modal that searches every entity and routes to it.
 */
export function Spotlight() {
  const [open, setOpen] = useState(false)
  const insets = useSafeAreaInsets()
  const pathname = usePathname()
  if (pathname.startsWith('/notes/')) return null

  return (
    <>
      <TouchableOpacity
        activeOpacity={0.85}
        onPress={() => setOpen(true)}
        style={[styles.fab, { bottom: insets.bottom + 68 }]}
        accessibilityLabel="Search"
      >
        <Text style={styles.fabIcon}>⌕</Text>
      </TouchableOpacity>
      {open && <SpotlightModal onClose={() => setOpen(false)} />}
    </>
  )
}

const styles = StyleSheet.create({
  fab: {
    position: 'absolute',
    right: 16,
    width: 52,
    height: 52,
    borderRadius: 26,
    backgroundColor: '#262626',
    borderWidth: 1,
    borderColor: '#3f3f3f',
    alignItems: 'center',
    justifyContent: 'center',
    shadowColor: '#000',
    shadowOpacity: 0.4,
    shadowRadius: 8,
    shadowOffset: { width: 0, height: 2 },
    elevation: 6,
  },
  fabIcon: { color: '#e5e5e5', fontSize: 26, marginTop: -2 },
  backdrop: { flex: 1 },
  backdropPressable: {
    flex: 1,
    backgroundColor: 'rgba(0,0,0,0.5)',
    alignItems: 'center',
    justifyContent: 'flex-start',
    paddingTop: '18%',
  },
  panel: {
    width: '88%',
    maxWidth: 440,
    maxHeight: '70%',
    borderRadius: 12,
    borderWidth: 1,
    borderColor: '#262626',
    backgroundColor: '#171717',
    overflow: 'hidden',
  },
  searchRow: {
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    paddingHorizontal: 16,
    paddingVertical: 12,
  },
  searchInput: {
    borderRadius: 6,
    backgroundColor: '#262626',
    paddingHorizontal: 12,
    paddingVertical: 8,
    fontSize: 15,
    color: '#e5e5e5',
  },
  resultsList: { flexGrow: 0 },
  resultsEmptyContainer: { flexGrow: 1, justifyContent: 'center' },
  emptyText: { textAlign: 'center', paddingVertical: 20, fontSize: 13, color: '#525252' },
  resultRow: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingVertical: 12,
  },
  resultLabel: { flex: 1, fontSize: 15, color: '#d4d4d4' },
  resultType: { marginLeft: 8, fontSize: 11, color: '#525252' },
})
