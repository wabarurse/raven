import { createContext, useCallback, useContext, useState } from 'react'
import type { EntityType } from './api/types'

export type View = 'notes' | 'files' | 'hnotes' | 'todos' | 'events' | 'habits' | 'graph' | 'settings'

// Which feature screen owns each linkable entity type — lets the global
// spotlight jump straight to (and select) an entity from anywhere. Partial:
// email has no dedicated screen yet.
const VIEW_FOR_ENTITY: Partial<Record<EntityType, View>> = {
  note: 'notes',
  file: 'files',
  hnote: 'hnotes',
  todo: 'todos',
  event: 'events',
  habit: 'habits',
}

type SelectionMap = Partial<Record<View, string | undefined>>

type AppState = {
  activeView: View
  setActiveView: (v: View) => void
  /** Currently-selected entity id per feature view (lifted so spotlight can drive it). */
  selectedByView: SelectionMap
  setSelected: (view: View, id: string | undefined) => void
  /** Switch to the entity's screen and select it (used by the spotlight). */
  openEntity: (type: EntityType, id: string) => void
  spotlightOpen: boolean
  setSpotlightOpen: (open: boolean) => void
}

const AppStateContext = createContext<AppState | null>(null)

export function AppStateProvider({ children }: { children: React.ReactNode }) {
  const [activeView, setActiveView] = useState<View>('notes')
  const [selectedByView, setSelectedByView] = useState<SelectionMap>({})
  const [spotlightOpen, setSpotlightOpen] = useState(false)

  const setSelected = useCallback((view: View, id: string | undefined) => {
    setSelectedByView((prev) => ({ ...prev, [view]: id }))
  }, [])

  const openEntity = useCallback((type: EntityType, id: string) => {
    const view = VIEW_FOR_ENTITY[type]
    if (!view) return
    setSelectedByView((prev) => ({ ...prev, [view]: id }))
    setActiveView(view)
    setSpotlightOpen(false)
  }, [])

  return (
    <AppStateContext.Provider
      value={{
        activeView,
        setActiveView,
        selectedByView,
        setSelected,
        openEntity,
        spotlightOpen,
        setSpotlightOpen,
      }}
    >
      {children}
    </AppStateContext.Provider>
  )
}

export function useAppState(): AppState {
  const ctx = useContext(AppStateContext)
  if (!ctx) throw new Error('useAppState must be used inside AppStateProvider')
  return ctx
}
