import { describe, expect, it, beforeEach } from 'vitest'
import { nav } from './nav.svelte'
import { screenEasing } from './screenTransition'

beforeEach(() => {
  nav.stack = []
  nav.tab = 'notes'
  nav.direction = 'none'
  nav.drag = 0
  nav.dragging = false
  nav.scroll = {}
})

describe('nav stack', () => {
  it('records the direction each move went, so the screen can animate it', () => {
    nav.push({ kind: 'note', id: 'a' })
    expect(nav.direction).toBe('push')
    expect(nav.depth).toBe(1)

    nav.back()
    expect(nav.direction).toBe('pop')
    expect(nav.depth).toBe(0)

    // Nothing left to pop: the direction must not flip to 'pop' on a no-op.
    nav.direction = 'none'
    nav.back()
    expect(nav.direction).toBe('none')
  })

  it('gives every entry its own key, so replacing a note re-keys the layer', () => {
    nav.push({ kind: 'note', id: 'a' })
    const first = nav.top!.key
    nav.openNote('b')
    expect(nav.depth).toBe(1) // replaced, not stacked
    expect(nav.top!.key).not.toBe(first)
    expect(nav.top).toMatchObject({ kind: 'note', id: 'b' })
  })

  it('carries how a note should open (reading by default, editing for a new one)', () => {
    nav.openNote('a')
    expect(nav.top?.kind === 'note' && nav.top.mode).toBeUndefined()
    expect(nav.top?.kind === 'note' && nav.top.focusBody).toBeUndefined()
    nav.stack = []
    nav.openNote('b', undefined, { mode: 'live', focusBody: true })
    expect(nav.top).toMatchObject({ mode: 'live', focusBody: true })
  })

  it('leaving a tab clears the stack and keeps its remembered scroll offset', () => {
    nav.rememberScroll('notes', 420)
    nav.push({ kind: 'note', id: 'a' })
    nav.goTab('hnotes')
    expect(nav.depth).toBe(0)
    expect(nav.tab).toBe('hnotes')
    expect(nav.takeScroll('notes')).toBe(420)
    expect(nav.takeScroll('hnotes')).toBe(0)
  })
})

describe('screenEasing', () => {
  it('is cubic-bezier(.32,.72,0,1): pinned at both ends and front-loaded', () => {
    expect(screenEasing(0)).toBeCloseTo(0, 3)
    expect(screenEasing(1)).toBeCloseTo(1, 3)
    // Most of the distance is covered early — that is what makes it feel snappy.
    expect(screenEasing(0.25)).toBeGreaterThan(0.5)
    expect(screenEasing(0.5)).toBeGreaterThan(0.8)
    for (let x = 0; x <= 1; x += 0.1) expect(screenEasing(x)).toBeGreaterThanOrEqual(screenEasing(Math.max(0, x - 0.1)))
  })
})
