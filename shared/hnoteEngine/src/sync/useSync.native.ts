import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useCallback, useState } from 'react'
import { useEngineBaseUrl } from '../context'
import { countPendingChanges, isPushing, lastPushAt, push } from './push'
import type { SyncResult, SyncStatus } from './types'

const syncStatusKey = ['hnotes', 'sync-status'] as const

export function useSyncNow(): { syncNow: () => Promise<SyncResult>; syncing: boolean } {
  const baseUrl = useEngineBaseUrl()
  const qc = useQueryClient()
  const [syncing, setSyncing] = useState(false)

  const syncNow = useCallback(async (): Promise<SyncResult> => {
    setSyncing(true)
    try {
      return await push(baseUrl)
    } finally {
      setSyncing(false)
      qc.invalidateQueries({ queryKey: syncStatusKey })
    }
  }, [baseUrl, qc])

  return { syncNow, syncing }
}

export function useSyncStatus(): SyncStatus {
  const { data } = useQuery({
    queryKey: syncStatusKey,
    queryFn: (): SyncStatus => ({
      lastPushAt: lastPushAt(),
      pendingChanges: countPendingChanges(),
      syncing: isPushing(),
    }),
    // Cheap local counts; poll so scheduler-triggered pushes surface too.
    refetchInterval: 10_000,
    staleTime: 0,
  })
  return data ?? { lastPushAt: null, pendingChanges: 0, syncing: false }
}
