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
import { useHnotes } from '@hnote-engine'
import { compareByDegree, entityDegrees } from '@graph/degree'
import { useNotes } from '@/hooks/useNotes'
import { useTodos } from '@/hooks/useTodos'
import { useEvents } from '@/hooks/useEvents'
import { useHabits } from '@/hooks/useHabits'
import { useCreateLink, useDeleteLink, useLinks, useLinksForEntity } from '@/hooks/useLinks'
import type { EntityType } from '@/lib/api/types'

type Props = {
  entityType: EntityType
  entityId: string
  onClose: () => void
}

// Entities searchable from the picker today. Extend this array as more
// feature screens (files, emails) come online.
function useSearchableEntities() {
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()
  const { data: todos = [] } = useTodos()
  const { data: events = [] } = useEvents()
  const { data: habits = [] } = useHabits()
  return [
    { type: 'note' as const, items: notes.map((n) => ({ id: n.id, label: n.content.slice(0, 60) || 'Empty note' })) },
    { type: 'hnote' as const, items: hnotes.map((h) => ({ id: h.id, label: h.title ?? 'Untitled' })) },
    { type: 'todo' as const, items: todos.map((t) => ({ id: t.id, label: t.name || 'Untitled todo' })) },
    { type: 'event' as const, items: events.map((e) => ({ id: e.id, label: e.name || 'Untitled event' })) },
    { type: 'habit' as const, items: habits.map((h) => ({ id: h.id, label: h.name || 'Untitled habit' })) },
  ]
}

export function LinkPicker({ entityType, entityId, onClose }: Props) {
  const [query, setQuery] = useState('')
  const searchable = useSearchableEntities()
  const { data: links = [] } = useLinks()
  const { data: existingLinks = [] } = useLinksForEntity(entityType, entityId)
  const createLink = useCreateLink()
  const deleteLink = useDeleteLink()

  const linkedEntities = new Set(
    existingLinks.map((link) => {
      const otherType = link.entityAId === entityId ? link.entityBType : link.entityAType
      const otherId = link.entityAId === entityId ? link.entityBId : link.entityAId
      return `${otherType}:${otherId}`
    }),
  )

  const degrees = useMemo(() => entityDegrees(links), [links])
  const results = searchable
    .flatMap(({ type, items }) =>
      items
        .filter((item) => item.id !== entityId || type !== entityType)
        .filter((item) => !linkedEntities.has(`${type}:${item.id}`))
        .filter((item) => item.label.toLowerCase().includes(query.toLowerCase()))
        .map((item) => ({ type, ...item })),
    )
    .sort((a, b) => compareByDegree(degrees, a, b))

  function handlePick(targetType: EntityType, targetId: string) {
    createLink.mutate({
      entity_a_type: entityType,
      entity_a_id: entityId,
      entity_b_type: targetType,
      entity_b_id: targetId,
    })
    setQuery('')
  }

  function labelFor(type: EntityType, id: string): string {
    const group = searchable.find((g) => g.type === type)
    return group?.items.find((i) => i.id === id)?.label ?? `${type} (${id.slice(0, 8)})`
  }

  return (
    <Modal visible transparent animationType="none" onRequestClose={onClose}>
      <KeyboardAvoidingView
        style={styles.backdrop}
        behavior={Platform.OS === 'ios' ? 'padding' : undefined}
      >
        <Pressable style={styles.backdropPressable} onPress={onClose}>
          <Pressable style={styles.panel} onPress={(e) => e.stopPropagation()}>
            <View style={styles.searchRow}>
              <TextInput
                value={query}
                onChangeText={setQuery}
                placeholder="Search notes, handwritten notes, todos, events, habits..."
                placeholderTextColor="#525252"
                style={styles.searchInput}
              />
            </View>

            {existingLinks.length > 0 && (
              <View style={styles.linkedSection}>
                <Text style={styles.linkedHeader}>Linked</Text>
                {existingLinks.map((link) => {
                  const otherType = link.entityAId === entityId ? link.entityBType : link.entityAType
                  const otherId = link.entityAId === entityId ? link.entityBId : link.entityAId
                  return (
                    <View key={link.id} style={styles.linkedRow}>
                      <Text style={styles.linkedLabel} numberOfLines={1}>
                        {labelFor(otherType, otherId)}
                      </Text>
                      <TouchableOpacity
                        onPress={() => deleteLink.mutate(link.id)}
                        style={styles.removeBtn}
                      >
                        <Text style={styles.removeBtnText}>×</Text>
                      </TouchableOpacity>
                    </View>
                  )
                })}
              </View>
            )}

            <FlatList
              data={results}
              keyExtractor={(item) => `${item.type}-${item.id}`}
              style={styles.resultsList}
              contentContainerStyle={results.length === 0 ? styles.resultsEmptyContainer : undefined}
              ListEmptyComponent={<Text style={styles.emptyText}>No matches</Text>}
              renderItem={({ item }) => (
                <TouchableOpacity style={styles.resultRow} onPress={() => handlePick(item.type, item.id)}>
                  <Text style={styles.resultLabel} numberOfLines={1}>
                    {item.label}
                  </Text>
                  <Text style={styles.resultType}>{item.type}</Text>
                </TouchableOpacity>
              )}
            />
          </Pressable>
        </Pressable>
      </KeyboardAvoidingView>
    </Modal>
  )
}

const styles = StyleSheet.create({
  backdrop: {
    flex: 1,
  },
  backdropPressable: {
    flex: 1,
    backgroundColor: 'rgba(0,0,0,0.5)',
    alignItems: 'center',
    justifyContent: 'center',
  },
  panel: {
    width: '88%',
    maxWidth: 420,
    maxHeight: '70%',
    borderRadius: 10,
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
    fontSize: 14,
    color: '#e5e5e5',
  },
  linkedSection: {
    borderBottomWidth: 1,
    borderBottomColor: '#262626',
    paddingHorizontal: 8,
    paddingVertical: 8,
  },
  linkedHeader: {
    paddingHorizontal: 8,
    paddingBottom: 4,
    fontSize: 11,
    fontWeight: '600',
    letterSpacing: 0.5,
    textTransform: 'uppercase',
    color: '#737373',
  },
  linkedRow: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    borderRadius: 6,
    paddingHorizontal: 8,
    paddingVertical: 6,
  },
  linkedLabel: { flex: 1, fontSize: 14, color: '#d4d4d4' },
  removeBtn: { marginLeft: 8, paddingHorizontal: 6, paddingVertical: 2 },
  removeBtnText: { fontSize: 16, color: '#737373' },
  resultsList: { flexGrow: 0 },
  resultsEmptyContainer: { flexGrow: 1, justifyContent: 'center' },
  emptyText: { textAlign: 'center', paddingVertical: 16, fontSize: 12, color: '#525252' },
  resultRow: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 16,
    paddingVertical: 10,
  },
  resultLabel: { flex: 1, fontSize: 14, color: '#d4d4d4' },
  resultType: { marginLeft: 6, fontSize: 11, color: '#525252' },
})
