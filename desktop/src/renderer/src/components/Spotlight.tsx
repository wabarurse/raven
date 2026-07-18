import { useEffect, useMemo, useRef, useState } from 'react'
import { useSearchableEntities } from '../hooks/useSearchableEntities'
import { useAppState } from '../lib/appState'
import type { EntityType } from '../lib/api/types'

const TYPE_LABEL: Partial<Record<EntityType, string>> = {
  note: 'Note',
  hnote: 'Handwritten',
  todo: 'Todo',
  event: 'Event',
  habit: 'Habit',
}

/**
 * Global spotlight search (WAB-9). Opened with Option+Space (or Cmd/Ctrl+K),
 * it searches every linkable entity and jumps to it. Arrow keys move the
 * selection, Enter opens, Escape closes.
 */
export function Spotlight() {
  const { openEntity, setSpotlightOpen } = useAppState()
  const [query, setQuery] = useState('')
  const [activeIndex, setActiveIndex] = useState(0)
  const searchable = useSearchableEntities()
  const listRef = useRef<HTMLDivElement>(null)

  const results = useMemo(() => {
    const q = query.trim().toLowerCase()
    return searchable
      .flatMap(({ type, items }) => items.map((item) => ({ type, ...item })))
      .filter((r) => (q ? r.label.toLowerCase().includes(q) : true))
      .slice(0, 50)
  }, [searchable, query])

  // Keep the highlighted row in range as the result set changes.
  useEffect(() => {
    setActiveIndex((i) => Math.min(i, Math.max(0, results.length - 1)))
  }, [results.length])

  // Scroll the active row into view as the user arrows through.
  useEffect(() => {
    const el = listRef.current?.querySelector<HTMLElement>(`[data-index="${activeIndex}"]`)
    el?.scrollIntoView({ block: 'nearest' })
  }, [activeIndex])

  function handleKeyDown(e: React.KeyboardEvent) {
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      setActiveIndex((i) => Math.min(i + 1, results.length - 1))
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      setActiveIndex((i) => Math.max(i - 1, 0))
    } else if (e.key === 'Enter') {
      e.preventDefault()
      const r = results[activeIndex]
      if (r) openEntity(r.type, r.id)
    } else if (e.key === 'Escape') {
      e.preventDefault()
      setSpotlightOpen(false)
    }
  }

  return (
    <div
      className="fixed inset-0 z-[100] flex items-start justify-center bg-black/50 pt-[15vh]"
      onClick={() => setSpotlightOpen(false)}
    >
      <div
        className="flex max-h-[60vh] w-[560px] max-w-[90vw] flex-col overflow-hidden rounded-xl border border-neutral-800 bg-neutral-900 shadow-2xl"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="border-b border-neutral-800 px-4 py-3">
          <input
            autoFocus
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={handleKeyDown}
            placeholder="Search notes, handwritten notes, todos, events, habits..."
            className="w-full bg-transparent text-base text-neutral-100 outline-none placeholder:text-neutral-600"
          />
        </div>

        <div ref={listRef} className="flex-1 overflow-y-auto p-2">
          {results.length === 0 ? (
            <p className="px-2 py-6 text-center text-sm text-neutral-600">No matches</p>
          ) : (
            results.map((r, i) => (
              <button
                key={`${r.type}-${r.id}`}
                data-index={i}
                onClick={() => openEntity(r.type, r.id)}
                onMouseMove={() => setActiveIndex(i)}
                className={`flex w-full items-center justify-between gap-3 rounded-md px-3 py-2 text-left ${
                  i === activeIndex ? 'bg-neutral-800' : 'hover:bg-neutral-800/60'
                }`}
              >
                <span className="truncate text-sm text-neutral-200">{r.label}</span>
                <span className="shrink-0 rounded bg-neutral-800 px-1.5 py-0.5 text-[10px] uppercase tracking-wider text-neutral-500">
                  {TYPE_LABEL[r.type] ?? r.type}
                </span>
              </button>
            ))
          )}
        </div>

        <div className="flex items-center gap-3 border-t border-neutral-800 px-4 py-2 text-[11px] text-neutral-600">
          <span>↑↓ to navigate</span>
          <span>↵ to open</span>
          <span>esc to close</span>
        </div>
      </div>
    </div>
  )
}
