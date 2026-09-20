// A small keyed query cache with the slice of TanStack Query behaviour v1
// relied on: shared entries per key, prefix invalidation (`['notes']` also
// refreshes `['notes','trash']`), stale time, refetch-on-focus and a
// data-dependent poll interval. Entries hold Svelte state, so any component
// reading `query.data` re-renders when a refetch lands.

import { untrack } from 'svelte'
import { toast } from './toast.svelte'

export type QueryKey = readonly unknown[]
type Status = 'pending' | 'success' | 'error'

export type QueryOptions<T> = {
  key: QueryKey
  fn: () => Promise<T>
  enabled?: boolean
  /** ms a result stays fresh for a newly mounted reader (default 60s). */
  staleTime?: number
  refetchOnFocus?: boolean
  /** Poll while mounted: ms until the next fetch, or false to stop. */
  refetchInterval?: (data: T | undefined) => number | false
}

const hash = (key: QueryKey) => JSON.stringify(key)

export class Entry<T = unknown> {
  data = $state<T | undefined>(undefined)
  error = $state<unknown>(undefined)
  status = $state<Status>('pending')
  fetching = $state(false)
  updatedAt = 0
  invalid = true
  observers = 0
  private inflight: Promise<void> | undefined
  private again = false

  constructor(readonly key: QueryKey, public fn: () => Promise<T>) {}

  /** Join an in-flight fetch; `force` (an invalidation) also queues one more after it. */
  fetch(force = false): Promise<void> {
    if (this.inflight) {
      if (force) this.again = true // the running fetch may predate the change
      return this.inflight
    }
    this.fetching = true
    this.invalid = false
    this.inflight = this.fn()
      .then(
        (data) => { this.data = data; this.error = undefined; this.status = 'success'; this.updatedAt = Date.now() },
        (error) => { this.error = error; this.status = 'error'; console.error('[query]', this.key, error) },
      )
      .finally(() => {
        this.fetching = false
        this.inflight = undefined
        if (this.again) { this.again = false; void this.fetch() }
      })
    return this.inflight
  }
}

class QueryCache {
  private entries = new Map<string, Entry>()

  entry<T>(key: QueryKey, fn: () => Promise<T>): Entry<T> {
    const id = hash(key)
    let entry = this.entries.get(id) as Entry<T> | undefined
    if (!entry) this.entries.set(id, (entry = new Entry(key, fn) as Entry<T>))
    else entry.fn = fn
    return entry
  }

  /** Mark every entry under `prefix` stale and refetch the mounted ones. */
  invalidate(prefix: QueryKey): Promise<void> {
    const matching = [...this.entries.values()].filter((e) => prefix.every((part, i) => hash([e.key[i]]) === hash([part])))
    return Promise.all(matching.map((e) => { e.invalid = true; return e.observers > 0 ? e.fetch(true) : undefined })).then(() => {})
  }

  /** Read (fetching if needed) outside a component. */
  async fetch<T>(key: QueryKey, fn: () => Promise<T>): Promise<T> {
    const entry = this.entry(key, fn)
    if (entry.invalid || entry.status !== 'success') await entry.fetch()
    if (entry.status === 'error') throw entry.error
    return entry.data as T
  }

  clear(): void {
    this.entries.clear()
  }
}

export const queryCache = new QueryCache()

export type Query<T> = {
  readonly data: T | undefined
  readonly error: unknown
  readonly isSuccess: boolean
  readonly isError: boolean
  readonly isLoading: boolean
  refetch: () => Promise<void>
}

/** Subscribe the calling component to a cached query. Call during component init. */
export function createQuery<T>(options: () => QueryOptions<T>): Query<T> {
  const current = $derived.by(() => {
    const o = options()
    return { o, entry: queryCache.entry(o.key, o.fn) }
  })

  $effect(() => {
    const { o, entry } = current
    // Only the key/options are dependencies; the entry's own state changing
    // must not tear the subscription down and set it up again.
    return untrack(() => subscribe(o, entry))
  })

  return {
    get data() { return current.o.enabled === false ? undefined : current.entry.data },
    get error() { return current.entry.error },
    get isSuccess() { return current.o.enabled !== false && current.entry.status === 'success' },
    get isError() { return current.o.enabled !== false && current.entry.status === 'error' },
    get isLoading() { return current.o.enabled !== false && current.entry.status === 'pending' },
    refetch: () => current.entry.fetch(),
  }
}

function subscribe<T>(o: QueryOptions<T>, entry: Entry<T>): (() => void) | undefined {
  if (o.enabled === false) return
  entry.observers++
  const staleTime = o.staleTime ?? 60_000
  if (entry.invalid || entry.status !== 'success' || Date.now() - entry.updatedAt > staleTime) void entry.fetch()
  let timer: ReturnType<typeof setTimeout> | undefined, stopped = false
  const schedule = () => {
    if (stopped || !o.refetchInterval) return
    const wait = o.refetchInterval(entry.data)
    if (wait === false) return
    timer = setTimeout(() => void entry.fetch().then(schedule), wait)
  }
  schedule()
  const onFocus = () => { if (Date.now() - entry.updatedAt > staleTime) void entry.fetch() }
  if (o.refetchOnFocus) window.addEventListener('focus', onFocus)
  return () => {
    stopped = true
    clearTimeout(timer)
    entry.observers--
    window.removeEventListener('focus', onFocus)
  }
}

/** A write with a pending flag; failures toast like v1's global mutation onError. */
export class Mutation<A extends unknown[], R> {
  pending = $state(false)
  constructor(private readonly fn: (...args: A) => Promise<R>, private readonly options: { toastErrors?: boolean } = {}) {}

  async run(...args: A): Promise<R> {
    this.pending = true
    try {
      return await this.fn(...args)
    } catch (error) {
      if (this.options.toastErrors !== false) toast.error(errorMessage(error))
      throw error
    } finally {
      this.pending = false
    }
  }

  /** Fire and forget (errors are already toasted). */
  mutate = (...args: A): void => { void this.run(...args).catch(() => {}) }
}

export function errorMessage(error: unknown, fallback = 'Something went wrong'): string {
  if (error && typeof error === 'object' && 'message' in error && typeof error.message === 'string') return error.message
  return fallback
}
