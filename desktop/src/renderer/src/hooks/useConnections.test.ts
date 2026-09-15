import { act, createElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Connection } from '../lib/api/types'
import {
  CONNECT_POLL_INTERVAL_MS,
  CONNECT_POLL_TIMEOUT_MS,
  connectionsPollInterval,
  useConnections,
  type ConnectionWait,
} from './useConnections'

// WAB-179: after Connect is clicked, /api/connections is polled every 2s until
// a `google` row shows up (then polling stops), and never longer than the
// backend's 5-minute OAuth state TTL. Without a pending wait there is no polling.

vi.mock('../lib/api/client', () => ({
  BASE_URL: 'http://stub',
  apiFetch: vi.fn(),
}))

import { apiFetch } from '../lib/api/client'
const apiFetchMock = vi.mocked(apiFetch)

const googleRow: Connection = {
  id: 'c1',
  application: 'google',
  scopes: ['https://www.googleapis.com/auth/calendar', 'https://www.googleapis.com/auth/tasks'],
  displayName: 'me@example.com',
  tokenExpiresAt: null,
  workspace: null,
  createdAt: '2026-09-05T00:00:00Z',
  updatedAt: '2026-09-05T00:00:00Z',
}

/** Serve `[]` for the first `emptyResponses` calls, then the Google row forever. */
function serveGoogleAfter(emptyResponses: number) {
  let calls = 0
  apiFetchMock.mockImplementation(async () => (++calls <= emptyResponses ? [] : [googleRow]))
}

describe('connectionsPollInterval', () => {
  const wait: ConnectionWait = { application: 'google', startedAt: 1_000 }

  it('does not poll without a pending wait', () => {
    expect(connectionsPollInterval(null, [], 1_000)).toBe(false)
    expect(connectionsPollInterval(undefined, undefined, 1_000)).toBe(false)
  })

  it('polls every CONNECT_POLL_INTERVAL_MS while the row is missing', () => {
    expect(connectionsPollInterval(wait, undefined, 1_000)).toBe(CONNECT_POLL_INTERVAL_MS)
    expect(connectionsPollInterval(wait, [], 1_000 + CONNECT_POLL_TIMEOUT_MS - 1)).toBe(CONNECT_POLL_INTERVAL_MS)
    expect(connectionsPollInterval(wait, [{ ...googleRow, application: 'other' }], 1_000)).toBe(CONNECT_POLL_INTERVAL_MS)
  })

  it('stops once the row exists', () => {
    expect(connectionsPollInterval(wait, [googleRow], 1_000)).toBe(false)
  })

  it('stops after the timeout', () => {
    expect(connectionsPollInterval(wait, [], 1_000 + CONNECT_POLL_TIMEOUT_MS)).toBe(false)
  })
})

describe('useConnections polling', () => {
  let container: HTMLDivElement
  let root: Root
  let client: QueryClient
  let latest: Connection[] | undefined

  function Probe({ wait }: { wait: ConnectionWait | null }) {
    latest = useConnections(wait).data
    return null
  }

  async function mount(wait: ConnectionWait | null) {
    await act(async () => {
      // vitest.config.ts has no React plugin, so no JSX here.
      root.render(createElement(QueryClientProvider, { client }, createElement(Probe, { wait })))
    })
    await elapse(0) // let the initial fetch resolve
  }

  // TanStack notifies React observers on a setTimeout(0), which the fake clock
  // schedules 1ms after the tick that created it — so after advancing, step one
  // more millisecond so the new result reaches the component.
  async function elapse(ms: number) {
    await act(async () => {
      await vi.advanceTimersByTimeAsync(ms)
      await vi.advanceTimersByTimeAsync(1)
    })
  }

  beforeEach(() => {
    ;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
    vi.useFakeTimers()
    apiFetchMock.mockReset()
    client = new QueryClient({ defaultOptions: { queries: { retry: false } } })
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
    latest = undefined
  })

  afterEach(async () => {
    await act(async () => root.unmount())
    client.clear()
    container.remove()
    vi.useRealTimers()
  })

  it('polls every 2s until the google row appears, then stops', async () => {
    serveGoogleAfter(3)
    await mount({ application: 'google', startedAt: Date.now() })
    expect(apiFetchMock).toHaveBeenCalledTimes(1) // initial fetch
    expect(latest).toEqual([])

    await elapse(CONNECT_POLL_INTERVAL_MS)
    expect(apiFetchMock).toHaveBeenCalledTimes(2)
    await elapse(CONNECT_POLL_INTERVAL_MS)
    expect(apiFetchMock).toHaveBeenCalledTimes(3)
    expect(latest).toEqual([])

    await elapse(CONNECT_POLL_INTERVAL_MS)
    expect(apiFetchMock).toHaveBeenCalledTimes(4)
    expect(latest).toEqual([googleRow])

    // Connected: no more requests, however long we wait.
    await elapse(CONNECT_POLL_INTERVAL_MS * 10)
    expect(apiFetchMock).toHaveBeenCalledTimes(4)
    expect(apiFetchMock).toHaveBeenCalledWith('/api/connections')
  })

  it('does not poll when nothing is being awaited', async () => {
    serveGoogleAfter(Infinity)
    await mount(null)
    expect(apiFetchMock).toHaveBeenCalledTimes(1)
    await elapse(CONNECT_POLL_INTERVAL_MS * 10)
    expect(apiFetchMock).toHaveBeenCalledTimes(1)
  })

  it('gives up after the 5-minute OAuth state TTL', async () => {
    serveGoogleAfter(Infinity)
    await mount({ application: 'google', startedAt: Date.now() })
    const beforeTimeout = CONNECT_POLL_TIMEOUT_MS - CONNECT_POLL_INTERVAL_MS
    await elapse(beforeTimeout)
    const callsWhilePolling = apiFetchMock.mock.calls.length
    expect(callsWhilePolling).toBeGreaterThanOrEqual(beforeTimeout / CONNECT_POLL_INTERVAL_MS)

    await elapse(CONNECT_POLL_INTERVAL_MS * 2)
    const callsAtTimeout = apiFetchMock.mock.calls.length
    expect(callsAtTimeout - callsWhilePolling).toBeLessThanOrEqual(1)
    await elapse(CONNECT_POLL_INTERVAL_MS * 30)
    expect(apiFetchMock).toHaveBeenCalledTimes(callsAtTimeout)
    expect(latest).toEqual([])
  })
})
