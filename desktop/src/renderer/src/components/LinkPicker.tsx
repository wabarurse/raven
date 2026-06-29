import { useState } from 'react'
import { useNotes } from '../hooks/useNotes'
import { useHnotes } from '../hooks/useHnotes'
import { useTodos } from '../hooks/useTodos'
import { useEvents } from '../hooks/useEvents'
import { useHabits } from '../hooks/useHabits'
import { useLinksForEntity, useCreateLink, useDeleteLink } from '../hooks/useLinks'
import type { EntityType } from '../lib/api/types'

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
  const { data: existingLinks = [] } = useLinksForEntity(entityType, entityId)
  const createLink = useCreateLink()
  const deleteLink = useDeleteLink()

  const results = searchable.flatMap(({ type, items }) =>
    items
      .filter((item) => item.id !== entityId || type !== entityType)
      .filter((item) => item.label.toLowerCase().includes(query.toLowerCase()))
      .map((item) => ({ type, ...item })),
  )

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
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/50" onClick={onClose}>
      <div
        className="flex max-h-[70vh] w-[420px] flex-col rounded-lg border border-neutral-800 bg-neutral-900 shadow-xl"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="border-b border-neutral-800 px-4 py-3">
          <input
            autoFocus
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search notes, handwritten notes, todos, events, habits..."
            className="w-full rounded bg-neutral-800 px-3 py-1.5 text-sm text-neutral-200 outline-none focus:ring-1 focus:ring-neutral-600 placeholder:text-neutral-600"
          />
        </div>

        {existingLinks.length > 0 && (
          <div className="border-b border-neutral-800 px-2 py-2">
            <p className="px-2 pb-1 text-xs font-semibold uppercase tracking-wider text-neutral-500">
              Linked
            </p>
            {existingLinks.map((link) => {
              const otherType = link.entityAId === entityId ? link.entityBType : link.entityAType
              const otherId = link.entityAId === entityId ? link.entityBId : link.entityAId
              return (
                <div key={link.id} className="flex items-center justify-between rounded px-2 py-1 hover:bg-neutral-800">
                  <span className="truncate text-sm text-neutral-300">{labelFor(otherType, otherId)}</span>
                  <button
                    onClick={() => deleteLink.mutate(link.id)}
                    className="ml-2 rounded p-0.5 text-neutral-500 hover:text-red-400"
                    title="Remove link"
                  >
                    ×
                  </button>
                </div>
              )
            })}
          </div>
        )}

        <div className="flex-1 overflow-y-auto p-2">
          {results.length === 0 ? (
            <p className="px-2 py-4 text-center text-xs text-neutral-600">No matches</p>
          ) : (
            results.map((r) => (
              <button
                key={`${r.type}-${r.id}`}
                onClick={() => handlePick(r.type, r.id)}
                className="block w-full truncate rounded px-2 py-1.5 text-left text-sm text-neutral-300 hover:bg-neutral-800"
              >
                {r.label}
                <span className="ml-1.5 text-xs text-neutral-600">{r.type}</span>
              </button>
            ))
          )}
        </div>
      </div>
    </div>
  )
}
