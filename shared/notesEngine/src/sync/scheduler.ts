import { getBaseUrl, getSql } from '../local/adapter'
import { migrate } from '../local/schema'
import { pull } from './pull'
import { push } from './push'

/**
 * Bidirectional scheduler, deliberately timer-based (works identically in RN
 * and the Electron renderer). The app installs triggers appropriate to its
 * platform (mobile also wires AppState; desktop wires window focus).
 *
 * - initSyncEngine(): run local migrations once (call after configureSync).
 * - syncNow(): pull then push (used on launch, focus, and manual "Sync now").
 * - kickPush(): debounced push after a local write.
 * - startAutoSync(): periodic syncNow; returns an uninstaller.
 */

const PUSH_DEBOUNCE_MS = 1500
const DEFAULT_INTERVAL_MS = 30 * 1000

let migrated = false

export async function initSyncEngine(): Promise<void> {
  if (migrated) return
  await migrate(getSql())
  migrated = true
  console.info(`[sync] engine ready — API base = ${getBaseUrl()}`)
}

let syncing: Promise<void> | null = null

export function syncNow(): Promise<void> {
  if (syncing) return syncing
  syncing = (async () => {
    try {
      await pull()
    } catch (err) {
      console.error(`[sync] pull failed against ${getBaseUrl()}; will retry`, err)
    }
    try {
      await push()
    } catch (err) {
      console.error(`[sync] push failed against ${getBaseUrl()}; will retry`, err)
    }
  })().finally(() => {
    syncing = null
  })
  return syncing
}

let pushTimer: ReturnType<typeof setTimeout> | null = null

/** Debounced push — call after each local write; coalesces bursts. */
export function kickPush(): void {
  if (pushTimer) clearTimeout(pushTimer)
  pushTimer = setTimeout(() => {
    pushTimer = null
    push().catch((err) => console.error(`[sync] push failed against ${getBaseUrl()}; will retry`, err))
  }, PUSH_DEBOUNCE_MS)
}

/** Start periodic full syncs. Runs one immediately. Returns an uninstaller. */
export function startAutoSync(opts?: { intervalMs?: number }): () => void {
  const interval = opts?.intervalMs ?? DEFAULT_INTERVAL_MS
  void syncNow()
  const handle = setInterval(() => void syncNow(), interval)
  return () => clearInterval(handle)
}
