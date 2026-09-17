import { useNotes } from './useNotes'
import { useHnotes } from '@hnote-engine'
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
  return [
    { type: 'note', items: notes.map((n) => ({ id: n.id, label: n.title })) },
    { type: 'hnote', items: hnotes.map((h) => ({ id: h.id, label: h.title ?? 'Untitled' })) },
  ]
}

export function labelFor(groups: SearchableGroup[], type: EntityType, id: string): string {
  const group = groups.find((g) => g.type === type)
  return group?.items.find((i) => i.id === id)?.label ?? `${type} (${id.slice(0, 8)})`
}
