import { app } from './appState.svelte'
import { connectionKeys } from './data.svelte'
import { platform, type DeepLink } from './platform'
import { queryCache } from './query.svelte'

/**
 * WAB-179: `twozero://connected/<app>` (the OAuth callback page redirecting
 * back) jumps to Settings and refetches the connections list so the new
 * account shows up at once. Call once during App init.
 */
export function useDeepLinks(): void {
  $effect(() => {
    const bridge = platform().deepLink
    let disposed = false
    const handle = (link: DeepLink | null) => {
      if (disposed || link?.kind !== 'connected') return
      void queryCache.invalidate(connectionKeys.all)
      app.setActiveView('settings')
      void bridge.consumePending().catch(() => {})
    }
    const off = bridge.onDeepLink(handle)
    bridge.consumePending().then(handle).catch(() => {})
    return () => { disposed = true; off() }
  })
}
