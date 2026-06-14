import { useState } from 'react'
import { useCategories, useCreateCategory, useDeleteCategory } from '../hooks/useCategories'
import { useAppState, type View } from '../lib/appState'

const VIEW_TABS: { id: View; label: string }[] = [
  { id: 'notes', label: 'Notes' },
  { id: 'hnotes', label: 'Handwritten' },
]

export function Sidebar() {
  const { data: categories = [] } = useCategories()
  const createCategory = useCreateCategory()
  const deleteCategory = useDeleteCategory()
  const { activeCategoryId, setActiveCategoryId, activeView, setActiveView } = useAppState()
  const [newName, setNewName] = useState('')
  const [adding, setAdding] = useState(false)

  function handleAdd() {
    const name = newName.trim()
    if (!name) return
    createCategory.mutate({ name }, { onSuccess: () => { setNewName(''); setAdding(false) } })
  }

  return (
    <aside
      className="flex h-full flex-col border-r border-neutral-800 bg-neutral-950"
      style={{ width: 'var(--sidebar-width)', flexShrink: 0 }}
    >
      {/* macOS traffic-light drag region */}
      <div className="h-10 shrink-0" style={{ WebkitAppRegion: 'drag' } as React.CSSProperties} />

      {/* View tabs */}
      <div className="flex shrink-0 flex-col gap-0.5 px-2 pb-2">
        {VIEW_TABS.map((tab) => (
          <button
            key={tab.id}
            onClick={() => setActiveView(tab.id)}
            className={`w-full rounded-md px-3 py-1.5 text-left text-sm transition-colors ${
              activeView === tab.id
                ? 'bg-neutral-800 text-white font-medium'
                : 'text-neutral-400 hover:bg-neutral-900 hover:text-neutral-200'
            }`}
          >
            {tab.label}
          </button>
        ))}
      </div>

      <div className="mx-2 mb-2 h-px bg-neutral-800" />

      {/* Categories list */}
      <div className="flex-1 overflow-y-auto px-2">
        <button
          onClick={() => setActiveCategoryId(undefined)}
          className={`w-full rounded-md px-3 py-1.5 text-left text-sm transition-colors ${
            activeCategoryId === undefined
              ? 'bg-neutral-800 text-white font-medium'
              : 'text-neutral-400 hover:bg-neutral-900 hover:text-neutral-200'
          }`}
        >
          All
        </button>

        {categories.map((cat) => (
          <div key={cat.id} className="group flex items-center">
            <button
              onClick={() => setActiveCategoryId(cat.id)}
              className={`flex-1 rounded-md px-3 py-1.5 text-left text-sm transition-colors ${
                activeCategoryId === cat.id
                  ? 'bg-neutral-800 text-white font-medium'
                  : 'text-neutral-400 hover:bg-neutral-900 hover:text-neutral-200'
              }`}
            >
              {cat.icon && <span className="mr-1.5">{cat.icon}</span>}
              {cat.name}
            </button>
            <button
              onClick={() => deleteCategory.mutate(cat.id)}
              className="mr-1 hidden rounded p-0.5 text-neutral-600 hover:text-red-400 group-hover:block"
              title="Delete category"
            >
              ×
            </button>
          </div>
        ))}

        {/* Add category */}
        {adding ? (
          <div className="mt-1 flex gap-1 px-1">
            <input
              autoFocus
              value={newName}
              onChange={(e) => setNewName(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') handleAdd()
                if (e.key === 'Escape') { setAdding(false); setNewName('') }
              }}
              placeholder="Category name"
              className="flex-1 rounded bg-neutral-800 px-2 py-1 text-xs text-neutral-200 outline-none focus:ring-1 focus:ring-neutral-600 placeholder:text-neutral-600"
            />
            <button
              onClick={handleAdd}
              className="rounded bg-neutral-700 px-2 py-1 text-xs text-neutral-200 hover:bg-neutral-600 transition-colors"
            >
              Add
            </button>
          </div>
        ) : (
          <button
            onClick={() => setAdding(true)}
            className="mt-1 w-full rounded-md px-3 py-1.5 text-left text-xs text-neutral-600 hover:text-neutral-400 transition-colors"
          >
            + New category
          </button>
        )}
      </div>
    </aside>
  )
}
