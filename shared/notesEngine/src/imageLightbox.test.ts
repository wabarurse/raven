// WAB-198 — image zoom is too strong. One physical mouse scroll arrives as a
// burst of wheel events (Chromium smooth scrolling, trackpads), and each event
// used to apply the full 25% button step, so a single flick ran the lightbox
// from 25% to 800%. The wheel now zooms in proportion to the scrolled distance,
// and no single event can exceed one button step.
import { afterEach, describe, expect, it } from 'vitest'
import { closeEmbedLightbox, openEmbedLightbox, wheelZoomFactor } from './imageLightbox'

afterEach(() => {
  closeEmbedLightbox()
  document.body.innerHTML = ''
})

const wheel = (root: HTMLElement, deltaY: number, deltaMode = 0) => {
  const e = new WheelEvent('wheel', { deltaY, deltaMode, bubbles: true, cancelable: true })
  root.dispatchEvent(e)
  return e
}
const scaleOf = (root: HTMLElement) => Number(root.dataset.scale)

describe('wheelZoomFactor', () => {
  it('turns one 100px notch into roughly 10%, not the 25% button step', () => {
    expect(wheelZoomFactor({ deltaY: -100 })).toBeCloseTo(1.105, 3)
    expect(wheelZoomFactor({ deltaY: 100 })).toBeCloseTo(1 / 1.105, 3)
    expect(wheelZoomFactor({ deltaY: -100 })).toBeLessThan(1.25)
  })

  it('scales with the distance scrolled and is symmetric', () => {
    expect(wheelZoomFactor({ deltaY: -50 })).toBeLessThan(wheelZoomFactor({ deltaY: -100 }))
    expect(wheelZoomFactor({ deltaY: -100 }) * wheelZoomFactor({ deltaY: 100 })).toBeCloseTo(1, 6)
    expect(wheelZoomFactor({ deltaY: 0 })).toBe(1)
    expect(wheelZoomFactor({ deltaY: Number.NaN })).toBe(1)
  })

  it('never lets one event zoom more than one button step, however big its delta', () => {
    expect(wheelZoomFactor({ deltaY: -5000 })).toBe(1.25)
    expect(wheelZoomFactor({ deltaY: 5000 })).toBe(1 / 1.25)
  })

  it('normalises line and page delta modes to pixels', () => {
    // Firefox reports 3 lines per notch; treat that like a ~100px notch.
    expect(wheelZoomFactor({ deltaY: -3, deltaMode: 1 })).toBeCloseTo(Math.exp(0.12), 4)
    expect(wheelZoomFactor({ deltaY: -1, deltaMode: 2 })).toBe(1.25)
  })
})

describe('openEmbedLightbox wheel zoom', () => {
  const open = () => openEmbedLightbox({ kind: 'image', src: 'data:image/gif;base64,R0lGODlhAQABAAAAACw=', label: 'cat' })

  it('one notch zooms in a little and the event is consumed', () => {
    const root = open()
    expect(scaleOf(root)).toBe(1)
    const e = wheel(root, -100)
    expect(e.defaultPrevented).toBe(true)
    expect(scaleOf(root)).toBe(1.1052)
    wheel(root, 100)
    expect(scaleOf(root)).toBe(1)
  })

  it('a burst of events for one scroll stays far from the 800% ceiling', () => {
    const root = open()
    // Ten smooth-scroll sub-events of a single notch: a trackpad-style burst.
    for (let i = 0; i < 10; i++) wheel(root, -10)
    expect(scaleOf(root)).toBeCloseTo(1.105, 2)
    // Ten full notches in a row is still under 3×, not pinned at 8×.
    for (let i = 0; i < 10; i++) wheel(root, -100)
    expect(scaleOf(root)).toBeGreaterThan(2)
    expect(scaleOf(root)).toBeLessThan(3.1)
  })

  it('a single huge trackpad flick is capped at one button step and the range is still clamped', () => {
    const root = open()
    wheel(root, -100000)
    expect(scaleOf(root)).toBe(1.25)
    for (let i = 0; i < 100; i++) wheel(root, -100000)
    expect(scaleOf(root)).toBe(8)
    for (let i = 0; i < 100; i++) wheel(root, 100000)
    expect(scaleOf(root)).toBe(0.25)
  })
})
