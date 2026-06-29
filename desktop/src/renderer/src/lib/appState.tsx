import { createContext, useContext, useState } from 'react'

export type View = 'notes' | 'hnotes' | 'todos' | 'events' | 'habits' | 'graph' | 'settings'

type AppState = {
  activeView: View
  setActiveView: (v: View) => void
}

const AppStateContext = createContext<AppState | null>(null)

export function AppStateProvider({ children }: { children: React.ReactNode }) {
  const [activeView, setActiveView] = useState<View>('notes')

  return (
    <AppStateContext.Provider value={{ activeView, setActiveView }}>
      {children}
    </AppStateContext.Provider>
  )
}

export function useAppState(): AppState {
  const ctx = useContext(AppStateContext)
  if (!ctx) throw new Error('useAppState must be used inside AppStateProvider')
  return ctx
}
