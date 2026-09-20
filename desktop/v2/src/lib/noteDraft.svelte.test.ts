import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The per-note save queue (port of shared useNoteDraft): debounced saves, one
// write at a time, a failed save keeps the text and says so, and a newer
// stored copy only replaces the text when nothing is unsaved.

const run = vi.fn()
vi.mock('./data.svelte', () => ({ updateNote: { run: (...args: unknown[]) => run(...args) } }))
import { AUTOSAVE_MS } from '@notes-engine/constants'
import { NoteDraft } from './noteDraft.svelte'

describe('NoteDraft', () => {
  beforeEach(() => { vi.useFakeTimers(); run.mockReset(); run.mockResolvedValue(null) })
  afterEach(() => vi.useRealTimers())

  it('debounces typing into one save of the latest text', async () => {
    const draft = new NoteDraft('n1', 'a')
    draft.change('ab'); draft.change('abc')
    expect(draft.content).toBe('abc')
    await vi.advanceTimersByTimeAsync(AUTOSAVE_MS)
    expect(run).toHaveBeenCalledTimes(1)
    expect(run).toHaveBeenCalledWith('n1', { content: 'abc' })
  })

  it('flush saves immediately', async () => {
    const draft = new NoteDraft('n1', '')
    draft.change('now')
    await draft.flush()
    expect(run).toHaveBeenCalledWith('n1', { content: 'now' })
  })

  it('keeps unsaved text and reports when a save fails, then retries', async () => {
    run.mockRejectedValueOnce(new Error('disk full'))
    const draft = new NoteDraft('n1', '')
    draft.change('keep me')
    await draft.flush()
    expect(draft.error).toMatch(/could not be saved/)
    await draft.flush()
    expect(run).toHaveBeenLastCalledWith('n1', { content: 'keep me' })
    expect(draft.error).toBeNull()
  })

  it('takes a newer stored copy only when nothing is pending', async () => {
    const draft = new NoteDraft('n1', 'old')
    draft.receive('from sync')
    expect(draft.content).toBe('from sync')
    draft.change('typing')
    draft.receive('other device')
    expect(draft.content).toBe('typing')
  })
})
