/**
 * Coarse sync status for the subtle, non-blocking "pushing/pulling" pill,
 * plus the detail the phone's footer needs: how far a pull has got
 * ("Syncing… 24/126") and when the last one finished ("Synced · 2m ago").
 * Framework-free so any UI can subscribe; the Svelte apps subscribe directly.
 */
export type SyncStatus = 'idle' | 'pulling' | 'pushing' | 'pending' | 'error'
/**
 * Why the last run ended in 'error': the server rejected our api token (401 —
 * fix it in Settings; retrying won't help) or anything else (offline, 5xx —
 * the next run retries). Null while status isn't 'error'.
 */
export type SyncErrorKind = 'token' | 'other'
/** Items applied / items this pull knows about; null when nothing is in flight. */
export type SyncProgress = { done: number; total: number }

let status: SyncStatus = 'pending'
let errorKind: SyncErrorKind | null = null
let progress: SyncProgress | null = null
/** Epoch ms of the last sync that completed without error, or null. */
let lastSyncedAt: number | null = null
const listeners = new Set<() => void>()

function notify(): void {
  for (const l of listeners) l()
}

export function setSyncStatus(next: SyncStatus, kind: SyncErrorKind | null = null): void {
  const nextKind = next === 'error' ? kind ?? 'other' : null
  if (next === status && nextKind === errorKind) return
  status = next
  errorKind = nextKind
  // A run that ended (either way) has no progress left to report.
  if (next !== 'pulling' && next !== 'pushing') progress = null
  notify()
}

export function getSyncError(): SyncErrorKind | null {
  return errorKind
}

/** The wording every sync pill shows for the current error, or null when there is none. */
export function syncErrorLabel(kind: SyncErrorKind | null = errorKind): string | null {
  if (kind === 'token') return 'api token rejected'
  return kind ? 'sync failed' : null
}

export function getSyncStatus(): SyncStatus {
  return status
}

/** Called by the pull as it applies a delta; `null` clears the counter. */
export function setSyncProgress(next: SyncProgress | null): void {
  if (progress?.done === next?.done && progress?.total === next?.total) return
  progress = next
  notify()
}

export function getSyncProgress(): SyncProgress | null {
  return progress
}

export function markSynced(at = Date.now()): void {
  lastSyncedAt = at
  notify()
}

export function getLastSyncedAt(): number | null {
  return lastSyncedAt
}

export function subscribeSyncStatus(cb: () => void): () => void {
  listeners.add(cb)
  return () => listeners.delete(cb)
}
