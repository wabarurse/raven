export type SyncStatus = {
  /** ISO timestamp of the last successful push, or null if never pushed. */
  lastPushAt: string | null
  /** Rows with unpushed changes (hnotes + pages + images + tombstones). */
  pendingChanges: number
  /** True while a push is in flight. */
  syncing: boolean
}

export type SyncResult =
  | { pushed: true; serverTime: string }
  | { pushed: false; reason: 'nothing-dirty' | 'already-running' }
