import { describe, expect, it, vi } from 'vitest'
import { getLastSyncedAt, getSyncProgress, getSyncStatus, markSynced, setSyncProgress, setSyncStatus, subscribeSyncStatus } from './statusStore'

describe('sync status store', () => {
  it('notifies subscribers when progress changes, not only the coarse status', () => {
    const seen = vi.fn()
    const off = subscribeSyncStatus(seen)
    setSyncStatus('pulling')
    setSyncProgress({ done: 3, total: 10 })
    expect(getSyncProgress()).toEqual({ done: 3, total: 10 })
    expect(seen).toHaveBeenCalledTimes(2)

    // The same numbers again are not news.
    setSyncProgress({ done: 3, total: 10 })
    expect(seen).toHaveBeenCalledTimes(2)
    off()
  })

  it('drops the counter when the run ends, so a stale "24/126" never lingers', () => {
    setSyncStatus('pulling')
    setSyncProgress({ done: 24, total: 126 })
    setSyncStatus('idle')
    expect(getSyncProgress()).toBeNull()
    expect(getSyncStatus()).toBe('idle')
  })

  it('remembers when the last good sync finished', () => {
    const before = getLastSyncedAt()
    markSynced(1_700_000_000_000)
    expect(getLastSyncedAt()).toBe(1_700_000_000_000)
    expect(getLastSyncedAt()).not.toBe(before)
  })
})
