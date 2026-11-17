import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { installPalmGuard, isPalmTouch } from './penPriority'
import { longPress } from './longPress'

vi.mock('./haptics', () => ({ impact: vi.fn(), notify: vi.fn() }))

type FakeTouch = { identifier: number; touchType: 'stylus' | 'direct'; clientX: number; clientY: number }
const pen = (identifier = 1): FakeTouch => ({ identifier, touchType: 'stylus', clientX: 10, clientY: 10 })
const finger = (identifier = 2): FakeTouch => ({ identifier, touchType: 'direct', clientX: 40, clientY: 40 })

function touchEvent(type: string, touches: FakeTouch[], changed: FakeTouch[]): Event {
  const event = new Event(type, { bubbles: true, cancelable: true })
  Object.defineProperty(event, 'touches', { value: touches })
  Object.defineProperty(event, 'changedTouches', { value: changed })
  return event
}

function pointerEvent(type: string, pointerType: string, pointerId: number): Event {
  const event = new Event(type, { bubbles: true, cancelable: true })
  Object.defineProperty(event, 'pointerType', { value: pointerType })
  Object.defineProperty(event, 'pointerId', { value: pointerId })
  return event
}

describe('isPalmTouch', () => {
  it('is a non-pen touch while a pen is down', () => {
    expect(isPalmTouch({ touches: [pen(), finger()], changedTouches: [finger()] } as never)).toBe(true)
  })
  it('is not the pen itself, nor a finger with no pen around', () => {
    expect(isPalmTouch({ touches: [pen()], changedTouches: [pen()] } as never)).toBe(false)
    expect(isPalmTouch({ touches: [finger()], changedTouches: [finger()] } as never)).toBe(false)
  })
})

describe('installPalmGuard', () => {
  let root: HTMLDivElement
  let inner: HTMLButtonElement
  const seen = vi.fn()
  beforeEach(() => {
    root = document.createElement('div')
    inner = document.createElement('button')
    root.append(inner)
    document.body.append(root)
    seen.mockReset()
    for (const type of ['touchstart', 'pointerdown', 'contextmenu', 'selectstart', 'gesturestart', 'click']) inner.addEventListener(type, seen)
  })
  afterEach(() => root.remove())

  it('lets finger touches and menus through when no pen is down', () => {
    const guard = installPalmGuard(root)
    const start = touchEvent('touchstart', [finger()], [finger()])
    inner.dispatchEvent(start)
    inner.dispatchEvent(new Event('contextmenu', { bubbles: true, cancelable: true }))
    inner.dispatchEvent(new Event('click', { bubbles: true, cancelable: true }))
    expect(start.defaultPrevented).toBe(false)
    expect(seen).toHaveBeenCalledTimes(3)
    guard.destroy()
  })

  it('swallows a palm touch, its click and the callout while the pen touches the page', () => {
    const guard = installPalmGuard(root)
    const penDown = touchEvent('touchstart', [pen()], [pen()])
    inner.dispatchEvent(penDown)
    expect(penDown.defaultPrevented).toBe(false)
    expect(guard.penDown).toBe(true)

    const palm = touchEvent('touchstart', [pen(), finger()], [finger()])
    inner.dispatchEvent(palm)
    const menu = new Event('contextmenu', { bubbles: true, cancelable: true })
    inner.dispatchEvent(menu)
    const click = new Event('click', { bubbles: true, cancelable: true })
    inner.dispatchEvent(click)
    expect(palm.defaultPrevented).toBe(true)
    expect(menu.defaultPrevented).toBe(true)
    expect(click.defaultPrevented).toBe(true)
    expect(seen).toHaveBeenCalledTimes(1) // only the pen's own touchstart

    inner.dispatchEvent(touchEvent('touchend', [], [pen()]))
    expect(guard.penDown).toBe(false)
    guard.destroy()
  })

  it('tracks pen pointers and the native canvas pencil contact', () => {
    const guard = installPalmGuard(root)
    inner.dispatchEvent(pointerEvent('pointerdown', 'pen', 7))
    const palmPointer = pointerEvent('pointerdown', 'touch', 8)
    inner.dispatchEvent(palmPointer)
    expect(palmPointer.defaultPrevented).toBe(true)
    inner.dispatchEvent(pointerEvent('pointerup', 'pen', 7))
    expect(guard.penDown).toBe(false)

    guard.setNativePen(true)
    const pinch = new Event('gesturestart', { bubbles: true, cancelable: true })
    inner.dispatchEvent(pinch)
    const palm = touchEvent('touchstart', [finger()], [finger()])
    inner.dispatchEvent(palm)
    expect(pinch.defaultPrevented).toBe(true)
    expect(palm.defaultPrevented).toBe(true)
    guard.setNativePen(false)
    const tap = touchEvent('touchstart', [finger(3)], [finger(3)])
    inner.dispatchEvent(tap)
    expect(tap.defaultPrevented).toBe(false)
    guard.destroy()
  })
})

describe('longPress pen priority', () => {
  beforeEach(() => vi.useFakeTimers())
  afterEach(() => vi.useRealTimers())

  it('fires for one steady finger', () => {
    const row = document.createElement('div')
    const onHold = vi.fn()
    const action = longPress(row, onHold)
    row.dispatchEvent(touchEvent('touchstart', [finger()], [finger()]))
    vi.advanceTimersByTime(600)
    expect(onHold).toHaveBeenCalledTimes(1)
    action.destroy()
  })

  it('does not fire for a palm that lands while the pen is down', () => {
    const row = document.createElement('div')
    const onHold = vi.fn()
    const action = longPress(row, onHold)
    row.dispatchEvent(touchEvent('touchstart', [pen(), finger()], [finger()]))
    vi.advanceTimersByTime(600)
    expect(onHold).not.toHaveBeenCalled()
    action.destroy()
  })

  it('a pencil (or second contact) landing cancels a pending press', () => {
    const row = document.createElement('div')
    const onHold = vi.fn()
    const action = longPress(row, onHold)
    row.dispatchEvent(touchEvent('touchstart', [finger()], [finger()]))
    vi.advanceTimersByTime(200)
    row.dispatchEvent(touchEvent('touchstart', [finger(), pen()], [pen()]))
    vi.advanceTimersByTime(600)
    expect(onHold).not.toHaveBeenCalled()
    action.destroy()
  })
})
