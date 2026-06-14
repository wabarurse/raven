import { createContext, useContext, useState } from 'react'

export type View = 'notes' | 'hnotes'

type AppState = {
  activeCategoryId: string | undefined
  setActiveCategoryId: (id: string | undefined) => void
  activeView: View
  setActiveView: (v: View) => void
}

const AppStateContext = createContext<AppState | null>(null)

export function AppStateProvider({ children }: { children: React.ReactNode }) {
  const [activeCategoryId, setActiveCategoryId] = useState<string | undefined>(undefined)
  const [activeView, setActiveView] = useState<View>('notes')

  return (
    <AppStateContext.Provider
      value={{ activeCategoryId, setActiveCategoryId, activeView, setActiveView }}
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
