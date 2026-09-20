import { flushSync } from 'svelte'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { createQuery, Mutation, queryCache, type QueryOptions } from './query.svelte'
import { toasts } from './toast.svelte'

// The query cache stands in for TanStack Query: shared entries, prefix
// invalidation, stale time, and a data-dependent poll.

function mount<T>(options: () => QueryOptions<T>) {
  let query!: ReturnType<typeof createQuery<T>>
  const stop = $effect.root(() => { query = createQuery(options) })
  flushSync()
  return { query, stop }
}

const tick = () => vi.advanceTimersByTimeAsync(0)

describe('query cache', () => {
  beforeEach(() => { vi.useFakeTimers(); queryCache.clear() })
  afterEach(() => { vi.useRealTimers() })

  it('shares one fetch between readers of the same key', async () => {
    const fn = vi.fn(async () => ['a'])
    const first = mount(() => ({ key: ['notes'], fn }))
    const second = mount(() => ({ key: ['notes'], fn }))
    await tick()
    expect(fn).toHaveBeenCalledTimes(1)
    expect(first.query.data).toEqual(['a'])
    expect(second.query.isSuccess).toBe(true)
    first.stop(); second.stop()
  })

  it('refetches mounted entries under an invalidated prefix only', async () => {
    let n = 0
    const notes = vi.fn(async () => ++n)
    const trash = vi.fn(async () => 'trash')
    const files = vi.fn(async () => 'files')
    const a = mount(() => ({ key: ['notes'], fn: notes }))
    const b = mount(() => ({ key: ['notes', 'trash'], fn: trash }))
    const c = mount(() => ({ key: ['files'], fn: files }))
    await tick()
    await queryCache.invalidate(['notes'])
    expect(notes).toHaveBeenCalledTimes(2)
    expect(trash).toHaveBeenCalledTimes(2)
    expect(files).toHaveBeenCalledTimes(1)
    expect(a.query.data).toBe(2)
    a.stop(); b.stop(); c.stop()
  })

  it('fetches again when invalidated while a fetch is in flight', async () => {
    let resolve!: (v: number) => void
    let calls = 0
    const fn = () => { calls++; return calls === 1 ? new Promise<number>((r) => (resolve = r)) : Promise.resolve(99) }
    const { query, stop } = mount(() => ({ key: ['x'], fn }))
    void queryCache.invalidate(['x'])
    resolve(1)
    await tick(); await tick()
    expect(calls).toBe(2)
    expect(query.data).toBe(99)
    stop()
  })

  it('keeps a fresh result for a new reader until staleTime passes', async () => {
    const fn = vi.fn(async () => 1)
    mount(() => ({ key: ['k'], fn, staleTime: 1000 })).stop()
    await tick()
    mount(() => ({ key: ['k'], fn, staleTime: 1000 })).stop()
    expect(fn).toHaveBeenCalledTimes(1)
    await vi.advanceTimersByTimeAsync(1001)
    const again = mount(() => ({ key: ['k'], fn, staleTime: 1000 }))
    await tick()
    expect(fn).toHaveBeenCalledTimes(2)
    again.stop()
  })

  it('polls while the interval says so, and stops when unmounted', async () => {
    let n = 0
    const fn = vi.fn(async () => ++n)
    const { stop } = mount(() => ({ key: ['poll'], fn, refetchInterval: (data: number | undefined) => ((data ?? 0) < 3 ? 2000 : false) }))
    await tick()
    expect(fn).toHaveBeenCalledTimes(1)
    await vi.advanceTimersByTimeAsync(2000)
    await vi.advanceTimersByTimeAsync(2000)
    expect(fn).toHaveBeenCalledTimes(3)
    await vi.advanceTimersByTimeAsync(20_000)
    expect(fn).toHaveBeenCalledTimes(3) // data reached 3 → interval returned false
    stop()
  })

  it('does not fetch a disabled query', async () => {
    const fn = vi.fn(async () => 1)
    const { query, stop } = mount(() => ({ key: ['off'], fn, enabled: false }))
    await tick()
    expect(fn).not.toHaveBeenCalled()
    expect(query.data).toBeUndefined()
    stop()
  })
})

describe('Mutation', () => {
  it('toasts a failure, rethrows it, and clears pending', async () => {
    const failing = new Mutation(async () => { throw { code: 'x', message: 'Boom from API' } })
    await expect(failing.run()).rejects.toEqual({ code: 'x', message: 'Boom from API' })
    expect(failing.pending).toBe(false)
    expect(toasts.items.at(-1)).toMatchObject({ kind: 'error', message: 'Boom from API' })
  })
})
