import { createContext, useContext } from 'react'
import type { ReactNode } from 'react'

const EngineCtx = createContext('')

type Props = { baseUrl: string; children: ReactNode }

export function NotesEngineProvider({ baseUrl, children }: Props) {
  return <EngineCtx.Provider value={baseUrl}>{children}</EngineCtx.Provider>
}

export function useEngineBaseUrl(): string {
  return useContext(EngineCtx)
}
