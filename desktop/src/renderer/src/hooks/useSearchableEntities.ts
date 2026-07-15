import { useNotes } from './useNotes'
import { useHnotes } from '@hnote-engine'
import { useTodos } from './useTodos'
import { useEvents } from './useEvents'
import { useHabits } from './useHabits'
import type { EntityType } from '../lib/api/types'

export type SearchableGroup = {
  type: EntityType
  items: { id: string; label: string }[]
}

/**
 * The entities the link picker / links panel can search and label. Extend this
 * as more feature screens (files, emails) come online.
 */
export function useSearchableEntities(): SearchableGroup[] {
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()
  const { data: todos = [] } = useTodos()
  const { data: events = [] } = useEvents()
  const { data: habits = [] } = useHabits()
  return [
    { type: 'note', items: notes.map((n) => ({ id: n.id, label: n.content.slice(0, 60) || 'Empty note' })) },
    { type: 'hnote', items: hnotes.map((h) => ({ id: h.id, label: h.title ?? 'Untitled' })) },
    { type: 'todo', items: todos.map((t) => ({ id: t.id, label: t.name || 'Untitled todo' })) },
    { type: 'event', items: events.map((e) => ({ id: e.id, label: e.name || 'Untitled event' })) },
    { type: 'habit', items: habits.map((h) => ({ id: h.id, label: h.name || 'Untitled habit' })) },
  ]
}

export function labelFor(groups: SearchableGroup[], type: EntityType, id: string): string {
  const group = groups.find((g) => g.type === type)
  return group?.items.find((i) => i.id === id)?.label ?? `${type} (${id.slice(0, 8)})`
}
