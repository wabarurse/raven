import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DOUBLE_TAP_MS, installDoubleTap } from './doubleTap'

let root: HTMLDivElement
let off: () => void
let fired: number
let enabled: boolean

function touch(target: Element, type: 'touchstart' | 'touchmove' | 'touchend', x = 100, y = 100, fingers = 1) {
  const event = new Event(type, { bubbles: true, cancelable: true })
  const list = type === 'touchend' ? [] : Array.from({ length: fingers }, (_, i) => ({ clientX: x + i * 40, clientY: y }))
  Object.defineProperty(event, 'touches', { value: list })
  target.dispatchEvent(event)
}
/** One quick tap, then `gap` ms pass. */
function tap(target: Element, gap = 0, x = 100, y = 100) {
  touch(target, 'touchstart', x, y)
  vi.advanceTimersByTime(40)
  touch(target, 'touchend')
  vi.advanceTimersByTime(gap)
}

beforeEach(() => {
  vi.useFakeTimers()
  fired = 0
  enabled = true
  document.body.innerHTML = '<div id="root"><p id="text">hello</p><a id="link" data-href="https://x.test">x</a><input class="cm-task-checkbox" type="checkbox" id="box"><div class="cm-file-embed" id="embed"><span id="inner">e</span></div></div>'
  root = document.getElementById('root') as HTMLDivElement
  off = installDoubleTap(root, { onDoubleTap: () => fired++, enabled: () => enabled })
})
afterEach(() => { off(); vi.useRealTimers(); document.getSelection()?.removeAllRanges() })

describe('installDoubleTap', () => {
  const text = () => document.getElementById('text')!

  it('fires on two quick taps on text', () => {
    tap(text(), 100)
    tap(text())
    expect(fired).toBe(1)
  })

  it('does not fire for a single tap, or for taps too far apart in time', () => {
    tap(text())
    expect(fired).toBe(0)
    tap(text(), DOUBLE_TAP_MS + 50)
    tap(text())
    expect(fired).toBe(0)
  })

  it('does not fire when the taps land far apart', () => {
    tap(text(), 50, 20, 100)
    tap(text(), 0, 300, 100)
    expect(fired).toBe(0)
  })

  it('a third tap right after a double tap starts a fresh pair', () => {
    tap(text(), 50); tap(text(), 50)
    expect(fired).toBe(1)
    tap(text())
    expect(fired).toBe(1)
  })

  it('is not a double tap when a finger scrolls or drags in between', () => {
    tap(text(), 50)
    touch(text(), 'touchstart')
    touch(text(), 'touchmove', 100, 160)
    touch(text(), 'touchend')
    expect(fired).toBe(0)
    // ...and the scrolled touch also cleared the first tap.
    tap(text())
    expect(fired).toBe(0)
  })

  it('a scroll event between the taps cancels the pair', () => {
    tap(text(), 50)
    text().dispatchEvent(new Event('scroll', { bubbles: false }))
    tap(text())
    expect(fired).toBe(0)
  })

  it('ignores a press that is held rather than tapped', () => {
    tap(text(), 50)
    touch(text(), 'touchstart')
    vi.advanceTimersByTime(600)
    touch(text(), 'touchend')
    expect(fired).toBe(0)
  })

  it('ignores a pinch (two fingers)', () => {
    tap(text(), 50)
    touch(text(), 'touchstart', 100, 100, 2)
    touch(text(), 'touchend')
    expect(fired).toBe(0)
  })

  it.each(['link', 'box', 'embed', 'inner'])('does not fire on #%s (it has its own tap meaning)', (id) => {
    const el = document.getElementById(id)!
    tap(el, 50); tap(el)
    expect(fired).toBe(0)
  })

  it('does not fire while text is selected', () => {
    const range = document.createRange()
    range.selectNodeContents(text())
    document.getSelection()!.removeAllRanges()
    document.getSelection()!.addRange(range)
    tap(text(), 50); tap(text())
    expect(fired).toBe(0)
  })

  it('respects enabled() (reading view only) and re-checks it each time', () => {
    enabled = false
    tap(text(), 50); tap(text())
    expect(fired).toBe(0)
    enabled = true
    tap(text(), 50); tap(text())
    expect(fired).toBe(1)
  })

  it('stops listening once removed', () => {
    off()
    tap(text(), 50); tap(text())
    expect(fired).toBe(0)
  })
})
