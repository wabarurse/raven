import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../lib/api/client'
import type { Connection } from '../lib/api/types'

export const connectionKeys = {
  all: ['connections'] as const,
}

// WAB-179: after the user clicks Connect the consent flow finishes in the
// system browser, and switching back to an already-visible Electron window
// fires no `visibilitychange`, so TanStack's refetch-on-focus never runs. Poll
// instead until the row shows up, and give up after the backend's OAuth state
// TTL (5 minutes) so an abandoned flow does not poll forever.
export const CONNECT_POLL_INTERVAL_MS = 2_000
export const CONNECT_POLL_TIMEOUT_MS = 5 * 60_000

/** "Poll /api/connections until an `application` row exists" — set on Connect. */
export type ConnectionWait = { application: string; startedAt: number }

export function hasConnection(rows: Connection[] | undefined, application: string): boolean {
  return !!rows?.some((c) => c.application === application)
}

/**
 * The `refetchInterval` for the connections query while `wait` is pending:
 * every CONNECT_POLL_INTERVAL_MS until the row appears or the wait times out,
 * `false` (no polling) otherwise.
 */
export function connectionsPollInterval(
  wait: ConnectionWait | null | undefined,
  rows: Connection[] | undefined,
  now: number = Date.now(),
): number | false {
  if (!wait) return false
  if (hasConnection(rows, wait.application)) return false
  if (now - wait.startedAt >= CONNECT_POLL_TIMEOUT_MS) return false
  return CONNECT_POLL_INTERVAL_MS
}

export function useConnections(wait?: ConnectionWait | null) {
  return useQuery({
    queryKey: connectionKeys.all,
    queryFn: () => apiFetch<Connection[]>('/api/connections'),
    refetchInterval: (query) => connectionsPollInterval(wait, query.state.data),
    // The window is typically unfocused/behind the browser while we wait.
    refetchIntervalInBackground: true,
  })
}

export function useDeleteConnection() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(`/api/connections/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: connectionKeys.all }),
  })
}

// WAB-217: Linear accounts connect with a personal API key. Several can be
// connected (one per workspace + user), so this never replaces existing rows.
export function useConnectLinear() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (apiKey: string) =>
      apiFetch<Connection>('/api/connections/linear', { method: 'POST', body: JSON.stringify({ apiKey }) }),
    onSuccess: () => qc.invalidateQueries({ queryKey: connectionKeys.all }),
  })
}
