import { describe, expect, it, beforeEach } from 'vitest'
import { nav, navigator } from './nav.svelte'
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

  it('stacks a note opened from a note, so back returns to it: list → A → B → back = A → back = list', () => {
    nav.rememberScroll('notes', 420)
    nav.openNote('a')
    const firstKey = nav.top!.key
    const visit = nav.visit
    nav.openNote('b')
    expect(nav.top!.key).not.toBe(firstKey)
    expect(nav.visit).toBe(visit + 1)
    expect(nav.depth).toBe(2)
    expect(nav.top).toMatchObject({ kind: 'note', id: 'b' })
    expect(nav.direction).toBe('push')

    nav.back()
    expect(nav.direction).toBe('pop')
    expect(nav.top).toMatchObject({ kind: 'note', id: 'a', key: firstKey })
    expect(nav.visit).toBe(visit + 2)
    nav.back()
    expect(nav.depth).toBe(0)
    expect(nav.tab).toBe('notes')
    expect(nav.visit).toBe(visit + 3)
    expect(nav.takeScroll('notes')).toBe(420)
  })

  it('never stacks the note already on top twice; an offset re-dispatches it under a new key', () => {
    nav.openNote('a')
    const first = nav.top!.key
    const visit = nav.visit
    nav.openNote('a')
    expect(nav.depth).toBe(1)
    expect(nav.top!.key).toBe(first) // plain re-open: nothing happens
    expect(nav.visit).toBe(visit)

    nav.openNote('a', 42)
    expect(nav.depth).toBe(1) // replaced, not stacked
    expect(nav.top!.key).not.toBe(first)
    expect(nav.top).toMatchObject({ kind: 'note', id: 'a', offset: 42 })
    expect(nav.visit).toBe(visit + 1)

    const offsetKey = nav.top!.key
    nav.openNote('a', undefined, { mode: 'live', focusBody: true })
    expect(nav.depth).toBe(1)
    expect(nav.top!.key).not.toBe(offsetKey)
    expect(nav.top).toMatchObject({ id: 'a', mode: 'live', focusBody: true })
    expect(nav.visit).toBe(visit + 2)

    // A → B → A is a real path (a back-link): it stacks, it does not pop.
    nav.openNote('b')
    nav.openNote('a')
    expect(nav.stack.map((e) => e.id)).toEqual(['a', 'b', 'a'])
  })

  it('an attachment or handwritten note opened from a note pops back to that note', () => {
    nav.openNote('a')
    nav.openNote('b')
    navigator.openEntity('file', 'f')
    expect(nav.top).toMatchObject({ kind: 'file', id: 'f' })
    nav.back()
    expect(nav.top).toMatchObject({ kind: 'note', id: 'b' })
    navigator.openEntity('hnote', 'h')
    expect(nav.depth).toBe(3)
    nav.back()
    expect(nav.top).toMatchObject({ kind: 'note', id: 'b' })
  })

  it('shared UI links (app.openEntity) stack notes the same way', () => {
    navigator.openEntity('note', 'a')
    navigator.openEntity('note', 'b')
    navigator.openEntity('note', 'b')
    expect(nav.stack.map((e) => e.id)).toEqual(['a', 'b'])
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
