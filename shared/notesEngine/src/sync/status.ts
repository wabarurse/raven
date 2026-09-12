import { useSyncExternalStore } from 'react'

/** Coarse sync status for the subtle, non-blocking "pushing/pulling" pill. */
export type SyncStatus = 'idle' | 'pulling' | 'pushing' | 'pending' | 'error'

let status: SyncStatus = 'pending'
const listeners = new Set<() => void>()

export function setSyncStatus(next: SyncStatus): void {
  if (next === status) return
  status = next
  for (const l of listeners) l()
}

export function getSyncStatus(): SyncStatus {
  return status
}

function subscribe(cb: () => void): () => void {
  listeners.add(cb)
  return () => listeners.delete(cb)
}

/** React hook: re-renders when the sync status changes. */
export function useSyncStatus(): SyncStatus {
  return useSyncExternalStore(subscribe, getSyncStatus, getSyncStatus)
}
