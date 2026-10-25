// The push/pop animation for the screen stack, and the interactive edge-swipe
// that drives the same animation with a finger.
//
// A pushed screen slides in from the right while the one underneath parallaxes
// ~30% left (iOS's own timing: 300ms on cubic-bezier(.32,.72,0,1)); back
// reverses it. The parallax itself is CSS (`.mobile-layer.is-under` in
// mobile.css) — only the entering/leaving screen needs a Svelte transition.
import type { TransitionConfig } from 'svelte/transition'
import { nav } from './nav.svelte'

export const SCREEN_MS = 300
/** Distance from the left edge where a back-swipe may start (px). */
const EDGE = 20
/** Release past this fraction of the width — or flick faster than FLICK — pops. */
const COMMIT = 0.35
const FLICK = 0.5 // px per ms

/** cubic-bezier(.32,.72,0,1) as an easing function (x1,y1,x2,y2 with p0/p3 fixed). */
export function screenEasing(x: number): number {
  const [x1, y1, x2, y2] = [0.32, 0.72, 0, 1]
  const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
  const cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
  const atX = (t: number) => ((ax * t + bx) * t + cx) * t
  const slope = (t: number) => (3 * ax * t + 2 * bx) * t + cx
  // Newton's method, then bisection for the flat stretches where it stalls.
  let t = x
  for (let i = 0; i < 8; i++) {
    const err = atX(t) - x
    if (Math.abs(err) < 1e-5) return ((ay * t + by) * t + cy) * t
    const d = slope(t)
    if (Math.abs(d) < 1e-6) break
    t -= err / d
  }
  let lo = 0, hi = 1
  t = x
  for (let i = 0; i < 20; i++) {
    const v = atX(t)
    if (Math.abs(v - x) < 1e-5) break
    if (v < x) lo = t
    else hi = t
    t = (lo + hi) / 2
  }
  return ((ay * t + by) * t + cy) * t
}

/** Where a committed swipe left the screen, so the pop continues from there. */
let handoff = 0

/** A screen entering the stack: in from the right (push) or held still (pop). */
export function screenIn(_node: Element): TransitionConfig {
  if (nav.direction !== 'push') return { duration: 0 }
  return { duration: SCREEN_MS, easing: screenEasing, css: (t) => `transform: translate3d(${(1 - t) * 100}%, 0, 0)` }
}

/** A screen leaving the stack: out to the right, continuing any swipe. */
export function screenOut(_node: Element): TransitionConfig {
  const from = handoff
  handoff = 0
  if (nav.direction !== 'pop') return { duration: 0 }
  const start = from * 100
  return {
    duration: Math.max(120, SCREEN_MS * (1 - from)),
    easing: screenEasing,
    css: (t) => `transform: translate3d(${start + (1 - t) * (100 - start)}%, 0, 0)`,
  }
}

/**
 * Svelte action for the screen stack: a drag starting in the left edge strip
 * tracks the finger, and a release past a third of the width (or a flick) pops.
 * Skipped when nothing is pushed, and over the PencilKit canvas, where a drag
 * is a pen stroke.
 */
export function edgeSwipe(node: HTMLElement): { destroy: () => void } {
  let startX = 0, startY = 0, lastX = 0, lastAt = 0, width = 1
  let tracking = false, claimed = false

  const reset = () => { tracking = false; claimed = false; nav.dragging = false; nav.drag = 0 }

  const down = (event: TouchEvent) => {
    reset()
    const touch = event.touches[0]
    if (!touch || event.touches.length > 1 || !nav.depth) return
    if (touch.clientX > EDGE) return
    const target = event.target as Element | null
    if (target?.closest('.mobile-hnote-canvas, .mobile-backdrop, .mobile-page-manager')) return
    width = node.getBoundingClientRect().width || window.innerWidth
    startX = lastX = touch.clientX
    startY = touch.clientY
    lastAt = event.timeStamp
    tracking = true
  }

  const move = (event: TouchEvent) => {
    if (!tracking) return
    const touch = event.touches[0]
    if (!touch) return
    const dx = touch.clientX - startX, dy = touch.clientY - startY
    if (!claimed) {
      // Vertical first: leave it to the list or the editor.
      if (Math.abs(dy) > Math.abs(dx) && Math.abs(dy) > 8) { tracking = false; return }
      if (dx < 8) return
      claimed = true
      nav.dragging = true
    }
    // Owning the gesture: stop the webview scrolling or selecting underneath.
    if (event.cancelable) event.preventDefault()
    nav.drag = Math.max(0, Math.min(1, dx / width))
    lastX = touch.clientX
    lastAt = event.timeStamp
  }

  const up = (event: TouchEvent) => {
    if (!claimed) { reset(); return }
    const touch = event.changedTouches?.[0]
    const elapsed = Math.max(1, event.timeStamp - lastAt)
    const velocity = touch ? (touch.clientX - lastX) / elapsed : 0
    const progress = nav.drag
    nav.dragging = false
    if (progress > COMMIT || velocity > FLICK) {
      handoff = progress
      nav.drag = 0
      nav.back()
    } else {
      nav.drag = 0 // CSS eases it back; `is-dragging` is already off.
    }
    tracking = false
    claimed = false
  }

  node.addEventListener('touchstart', down, { passive: true })
  node.addEventListener('touchmove', move, { passive: false })
  node.addEventListener('touchend', up)
  const cancel = () => reset()
  node.addEventListener('touchcancel', cancel)
  return {
    destroy: () => {
      node.removeEventListener('touchstart', down)
      node.removeEventListener('touchmove', move)
      node.removeEventListener('touchend', up)
      node.removeEventListener('touchcancel', cancel)
    },
  }
}
