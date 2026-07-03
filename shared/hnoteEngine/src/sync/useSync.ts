import type { SyncResult, SyncStatus } from './types'

/**
 * Desktop stub. Sync is a mobile concern (the iPad is the only writer;
 * desktop reads the server directly) — these exist so `index.ts` can export
 * the hooks unconditionally. Metro resolves `useSync.native.ts` instead.
 */

export function useSyncNow(): { syncNow: () => Promise<SyncResult>; syncing: boolean } {
  return {
    syncNow: async () => ({ pushed: false, reason: 'nothing-dirty' }),
    syncing: false,
  }
}

export function useSyncStatus(): SyncStatus {
  return { lastPushAt: null, pendingChanges: 0, syncing: false }
}
