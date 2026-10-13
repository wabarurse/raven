import { afterEach, expect, test, vi } from 'vitest'
import { PageSaveQueue } from './saveQueue'

afterEach(() => vi.useRealTimers())
const deferred = () => { let resolve!: () => void; const promise = new Promise<void>((r) => { resolve = r }); return { promise, resolve } }

test('flush waits for an active save and serializes a new edit behind it', async () => {
  vi.useFakeTimers()
  const first = deferred()
  const save = vi.fn().mockImplementationOnce(() => first.promise).mockResolvedValue(undefined)
  const queue = new PageSaveQueue(save, 1000)
  queue.schedule('page')
  await vi.advanceTimersByTimeAsync(1000)
  queue.schedule('page')
  const flushed = vi.fn()
  const flush = queue.flush().then(flushed)
  expect(save).toHaveBeenCalledTimes(1)
  expect(flushed).not.toHaveBeenCalled()
  first.resolve()
  await flush
  expect(save).toHaveBeenCalledTimes(2)
  expect(flushed).toHaveBeenCalledOnce()
})

test('a failed export stays pending for retry, and flush waits for other pages', async () => {
  const second = deferred()
  const save = vi.fn((id: string) => id === 'a' ? Promise.reject(new Error('disk full')) : second.promise)
  const queue = new PageSaveQueue(save, 10000)
  queue.schedule('a'); queue.schedule('b')
  const result = queue.flush().catch((error: Error) => error.message)
  second.resolve()
  expect(await result).toBe('disk full')
  save.mockImplementation(() => Promise.resolve())
  await queue.flush()
  expect(save.mock.calls.map(([id]) => id)).toEqual(['a', 'b', 'a'])
})

test('removed pages cannot start a delayed export', async () => {
  vi.useFakeTimers()
  const save = vi.fn().mockResolvedValue(undefined)
  const queue = new PageSaveQueue(save, 1000)
  queue.schedule('deleted'); queue.forget('deleted')
  await vi.runAllTimersAsync()
  await queue.flush()
  expect(save).not.toHaveBeenCalled()
})
