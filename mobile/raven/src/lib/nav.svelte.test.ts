import { afterEach, describe, expect, it, beforeEach, vi } from 'vitest'
import { nav, navigator } from './nav.svelte'
import { SCREEN_EASING, SCREEN_MS, move, remaining } from './screenTransition'

beforeEach(() => {
  vi.useFakeTimers()
  nav.stack = []
  nav.tab = 'notes'
  nav.direction = 'none'
  nav.drag = 0
  nav.dragging = false
  nav.settling = false
  nav.left()
  nav.scroll = {}
})
afterEach(() => { vi.useRealTimers() })

/** Let the last move's animation finish, as the next tap in a calm sequence would. */
const settled = () => vi.advanceTimersByTime(SCREEN_MS + 40)

describe('nav stack', () => {
  it('records the direction each move went, so the screen can animate it', () => {
    nav.push({ kind: 'note', id: 'a' })
    expect(nav.direction).toBe('push')
    expect(nav.depth).toBe(1)

    nav.back()
    expect(nav.direction).toBe('pop')
    expect(nav.depth).toBe(0)

    // Nothing left to pop: the direction must not flip to 'pop' on a no-op.
    settled()
    nav.direction = 'none'
    nav.back()
    expect(nav.direction).toBe('none')
  })

  it('ignores a second back while the screen is still leaving: a double tap from depth 2 lands on depth 1, not the list', () => {
    nav.openNote('a')
    nav.openNote('b')
    settled()
    nav.back()
    expect(nav.leaving).toBe(true)
    expect(nav.top).toMatchObject({ kind: 'note', id: 'a' })
    const visit = nav.visit
    // The second tap, 80ms later, on whatever is under the finger (the leaving B or the revealed A).
    vi.advanceTimersByTime(80)
    nav.back()
    expect(nav.depth).toBe(1)
    expect(nav.top).toMatchObject({ kind: 'note', id: 'a' })
    expect(nav.visit).toBe(visit)
    // Once B has gone, back works again.
    settled()
    expect(nav.leaving).toBe(false)
    nav.back()
    expect(nav.depth).toBe(0)
  })

  it('the outro tells nav how long the screen really takes to leave: a swipe shortens it, reduced motion ends it at once', () => {
    nav.openNote('a')
    nav.openNote('b')
    settled()
    nav.back()
    nav.left(120) // screenOut: a committed swipe had already carried it most of the way
    vi.advanceTimersByTime(119)
    expect(nav.leaving).toBe(true)
    vi.advanceTimersByTime(1)
    expect(nav.leaving).toBe(false)

    nav.openNote('b')
    settled()
    nav.back()
    nav.left(0) // screenOut under reduced motion: nothing animates, nothing to wait for
    expect(nav.leaving).toBe(false)
    nav.back()
    expect(nav.depth).toBe(0)
  })

  it('a push still settling does not count as leaving (an edge-swipe may take it over and pop it)', () => {
    nav.openNote('a')
    nav.openNote('b')
    expect(nav.settling).toBe(true)
    expect(nav.leaving).toBe(false)
    nav.back()
    expect(nav.depth).toBe(1)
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
    settled()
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
    settled()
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

describe('screen motion', () => {
  it('a partial move takes a proportional share of the full duration, never under the floor', () => {
    expect(remaining(1)).toBe(SCREEN_MS)
    expect(remaining(0.5)).toBe(SCREEN_MS / 2)
    expect(remaining(0.01)).toBe(120)
    expect(remaining(2)).toBe(SCREEN_MS)
    expect(remaining(-1)).toBe(120)
  })

  it('move() runs exactly one transform animation per element on the shared curve, replacing a running one', () => {
    const node = document.createElement('div')
    const started: { keyframes: Keyframe[]; options: KeyframeAnimationOptions }[] = []
    const animations: { cancel: ReturnType<typeof vi.fn>; onfinish: (() => void) | null; oncancel: (() => void) | null }[] = []
    node.animate = ((keyframes: Keyframe[], options: KeyframeAnimationOptions) => {
      started.push({ keyframes, options })
      const animation = { cancel: vi.fn(), onfinish: null, oncancel: null }
      animations.push(animation)
      return animation as unknown as Animation
    }) as typeof node.animate

    const first = move(node, 'translate3d(100%, 0, 0)', 'translate3d(0, 0, 0)', 340)
    expect(first).toBe(animations[0])
    expect(started[0].options).toMatchObject({ duration: 340, easing: SCREEN_EASING, fill: 'both' })
    expect(started[0].keyframes.map((k) => k.transform)).toEqual(['translate3d(100%, 0, 0)', 'translate3d(0, 0, 0)'])
    expect(node.style.willChange).toBe('transform')

    // A second move on the same element takes over: the first is cancelled, not stacked.
    move(node, 'translate3d(50%, 0, 0)', 'translate3d(0, 0, 0)', 170)
    expect(animations[0].cancel).toHaveBeenCalledTimes(1)
    expect(started).toHaveLength(2)

    // Once it ends, will-change is released and the (non-held) animation dropped.
    animations[1].onfinish?.()
    expect(node.style.willChange).toBe('')
    expect(animations[1].cancel).toHaveBeenCalledTimes(1)
  })

  it('move() with a zero duration (reduced motion) does nothing', () => {
    const node = document.createElement('div')
    node.animate = vi.fn() as unknown as typeof node.animate
    expect(move(node, 'a', 'b', 0)).toBeNull()
    expect(node.animate).not.toHaveBeenCalled()
  })
})
