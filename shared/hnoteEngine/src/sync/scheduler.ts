import { AppState, type AppStateStatus } from 'react-native'
import { hydrate, isHydrated } from './hydrate'
import { lastPushAt, push } from './push'

/**
 * Sync scheduling, deliberately without BGTaskScheduler/expo-background-task:
 * iOS background scheduling is opportunistic at best, and buys nothing here —
 * every edit is already durable on-device, so the server mirror only needs to
 * catch up when the app is actually used:
 *
 * - on foreground: hydrate if never hydrated, then push if the last
 *   successful push is older than PUSH_INTERVAL_MS (default: daily)
 * - on background: fire-and-forget push (iOS may kill it mid-flight —
 *   harmless, the protocol is idempotent and the foreground rule catches up)
 * - manual "Sync now" (useSyncNow) bypasses the interval check entirely
 */

export const PUSH_INTERVAL_MS = 24 * 60 * 60 * 1000

function pushIsDue(): boolean {
  const last = lastPushAt()
  if (!last) return true
  return Date.now() - new Date(last).getTime() > PUSH_INTERVAL_MS
}

let installed = false

/**
 * Install once at app root (mobile only). Returns an uninstaller.
 * `onHydrated` fires after a hydration pass actually pulled server data, so
 * the app can refresh queries fed by rows inserted outside react-query.
 */
export function installSyncScheduler(
  baseUrl: string,
  options?: { onHydrated?: () => void },
): () => void {
  if (installed) return () => {}
  installed = true

  const onChange = (state: AppStateStatus) => {
    if (state === 'active') {
      const wasHydrated = isHydrated()
      hydrate(baseUrl)
        .then((hydrated) => {
          if (hydrated && !wasHydrated) options?.onHydrated?.()
          if (pushIsDue()) return push(baseUrl)
        })
        .catch((err) => console.warn('Scheduled sync failed; will retry', err))
    } else if (state === 'background' || state === 'inactive') {
      push(baseUrl).catch((err) => console.warn('Background push failed; will retry', err))
    }
  }

  const subscription = AppState.addEventListener('change', onChange)
  // AppState starts 'active' without firing a change event — run the
  // foreground pass for the launch itself.
  onChange('active')

  return () => {
    subscription.remove()
    installed = false
  }
}
