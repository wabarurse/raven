import { flushSync } from 'svelte'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// WAB-179 (port of desktop/src/renderer/src/hooks/useConnections.test.ts):
// after Connect, /api/connections is polled every 2s until a `google` row
// shows up, never longer than the backend's 5-minute OAuth state TTL, and
// not at all without a pending wait.

vi.mock('@notes-engine/apiFetch', () => ({ apiFetch: vi.fn() }))
import { apiFetch } from '@notes-engine/apiFetch'
import { CONNECT_POLL_INTERVAL_MS, CONNECT_POLL_TIMEOUT_MS, connectionsPollInterval, useConnections, type Connection, type ConnectionWait } from './data.svelte'
import { queryCache } from './query.svelte'

const apiFetchMock = vi.mocked(apiFetch)
const googleRow: Connection = { id: 'c1', application: 'google', scopes: ['calendar'], displayName: 'me@example.com', tokenExpiresAt: null, workspace: null, createdAt: '2026-09-05T00:00:00Z', updatedAt: '2026-09-05T00:00:00Z' }

function serveGoogleAfter(emptyResponses: number) {
  let calls = 0
  apiFetchMock.mockImplementation((async () => (++calls <= emptyResponses ? [] : [googleRow])) as never)
}

describe('connectionsPollInterval', () => {
  const wait: ConnectionWait = { application: 'google', startedAt: 1_000 }
  it('does not poll without a pending wait', () => {
    expect(connectionsPollInterval(null, [], 1_000)).toBe(false)
    expect(connectionsPollInterval(undefined, undefined, 1_000)).toBe(false)
  })
  it('polls while the row is missing', () => {
    expect(connectionsPollInterval(wait, undefined, 1_000)).toBe(CONNECT_POLL_INTERVAL_MS)
    expect(connectionsPollInterval(wait, [{ ...googleRow, application: 'other' }], 1_000)).toBe(CONNECT_POLL_INTERVAL_MS)
  })
  it('stops once the row exists or after the timeout', () => {
    expect(connectionsPollInterval(wait, [googleRow], 1_000)).toBe(false)
    expect(connectionsPollInterval(wait, [], 1_000 + CONNECT_POLL_TIMEOUT_MS)).toBe(false)
  })
})

describe('useConnections polling', () => {
  let stop: () => void
  let latest: () => Connection[] | undefined
  const elapse = (ms: number) => vi.advanceTimersByTimeAsync(ms)

  function mount(wait: ConnectionWait | null) {
    stop = $effect.root(() => { const q = useConnections(() => wait); latest = () => q.data })
    flushSync()
  }

  beforeEach(() => { vi.useFakeTimers(); apiFetchMock.mockReset(); queryCache.clear() })
  afterEach(() => { stop?.(); vi.useRealTimers() })

  it('polls every 2s until the google row appears, then stops', async () => {
    serveGoogleAfter(3)
    mount({ application: 'google', startedAt: Date.now() })
    await elapse(0)
    expect(apiFetchMock).toHaveBeenCalledTimes(1)
    await elapse(CONNECT_POLL_INTERVAL_MS)
    await elapse(CONNECT_POLL_INTERVAL_MS)
    expect(apiFetchMock).toHaveBeenCalledTimes(3)
    expect(latest()).toEqual([])
    await elapse(CONNECT_POLL_INTERVAL_MS)
    expect(apiFetchMock).toHaveBeenCalledTimes(4)
    expect(latest()).toEqual([googleRow])
    await elapse(CONNECT_POLL_INTERVAL_MS * 10)
    expect(apiFetchMock).toHaveBeenCalledTimes(4)
    expect(apiFetchMock.mock.calls[0][1]).toBe('/api/connections')
  })

  it('does not poll when nothing is being awaited', async () => {
    serveGoogleAfter(Infinity)
    mount(null)
    await elapse(CONNECT_POLL_INTERVAL_MS * 10)
    expect(apiFetchMock).toHaveBeenCalledTimes(1)
  })

  it('gives up after the 5-minute OAuth state TTL', async () => {
    serveGoogleAfter(Infinity)
    mount({ application: 'google', startedAt: Date.now() })
    await elapse(CONNECT_POLL_TIMEOUT_MS + CONNECT_POLL_INTERVAL_MS * 2)
    const calls = apiFetchMock.mock.calls.length
    expect(calls).toBeGreaterThanOrEqual(CONNECT_POLL_TIMEOUT_MS / CONNECT_POLL_INTERVAL_MS - 1)
    await elapse(CONNECT_POLL_INTERVAL_MS * 30)
    expect(apiFetchMock).toHaveBeenCalledTimes(calls)
  })
})
