/**
 * Coarse sync status for the subtle, non-blocking "pushing/pulling" pill.
 * Framework-free so any UI can subscribe: the React hook lives in `status.ts`,
 * the Svelte desktop (desktop/v2) subscribes directly.
 */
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

export function subscribeSyncStatus(cb: () => void): () => void {
  listeners.add(cb)
  return () => listeners.delete(cb)
}
