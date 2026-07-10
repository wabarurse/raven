import { useAppState, type View } from '../lib/appState'
import { SyncStatusPill } from './SyncStatusPill'

const VIEW_TABS: { id: View; label: string }[] = [
  { id: 'notes', label: 'Notes' },
  { id: 'hnotes', label: 'Handwritten' },
  { id: 'todos', label: 'Todos' },
  { id: 'events', label: 'Events' },
  { id: 'habits', label: 'Habits' },
  { id: 'graph', label: 'Graph' },
  { id: 'settings', label: 'Settings' },
]

export function Sidebar() {
  const { activeView, setActiveView } = useAppState()

  return (
    <aside
      className="flex h-full flex-col border-r border-neutral-800 bg-neutral-950"
      style={{ width: 'var(--sidebar-width)', flexShrink: 0 }}
    >
      {/* macOS traffic-light drag region */}
      <div className="h-10 shrink-0" style={{ WebkitAppRegion: 'drag' } as React.CSSProperties} />

      {/* View tabs */}
      <div className="flex flex-1 flex-col gap-0.5 px-2 pb-2">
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

      {/* Subtle background-sync indicator */}
      <SyncStatusPill />
    </aside>
  )
}
