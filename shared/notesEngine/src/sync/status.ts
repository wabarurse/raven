import { useSyncExternalStore } from 'react'
import { getSyncStatus, subscribeSyncStatus, type SyncStatus } from './statusStore'

export type { SyncStatus } from './statusStore'
export { setSyncStatus, getSyncStatus, subscribeSyncStatus } from './statusStore'

/** React hook: re-renders when the sync status changes. */
export function useSyncStatus(): SyncStatus {
  return useSyncExternalStore(subscribeSyncStatus, getSyncStatus, getSyncStatus)
}
