import { useEffect } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { connectionKeys } from '../hooks/useConnections'
import { useAppState } from './appState'

// WAB-179: `twozero://` deep links, delivered by the main process through the
// preload bridge (src/preload/index.ts). Mirrors DeepLink in src/main/deepLink.ts.
export type DeepLink = { kind: 'connected'; application: string }

type DeepLinkBridge = {
  onDeepLink: (cb: (link: DeepLink) => void) => () => void
  consumePending: () => Promise<DeepLink | null>
}

declare global {
  interface Window {
    deepLink?: DeepLinkBridge
  }
}

/**
 * React to deep links: `twozero://connected/<app>` (the OAuth callback page
 * redirecting back to us) jumps to Settings and refetches the connections list
 * so the new account shows up immediately, without waiting for the poll.
 * Mount once, inside AppStateProvider + QueryClientProvider.
 */
export function useDeepLinks(): void {
  const { setActiveView } = useAppState()
  const queryClient = useQueryClient()

  useEffect(() => {
    const bridge = window.deepLink
    if (!bridge) return
    let disposed = false

    const handle = (link: DeepLink) => {
      if (disposed || link?.kind !== 'connected') return
      void queryClient.invalidateQueries({ queryKey: connectionKeys.all })
      setActiveView('settings')
    }

    const off = bridge.onDeepLink(handle)
    bridge.consumePending().then((link) => link && handle(link)).catch(() => {})
    return () => {
      disposed = true
      off()
    }
  }, [queryClient, setActiveView])
}
