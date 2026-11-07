// How the screen stack and the bottom sheets move: push, pop, the interactive
// edge-swipe, and a sheet's slide and drag. Every movement here is ONE
// Web Animations API animation on `transform` (`move()`), started
// synchronously in the same frame as the DOM change that caused it, on one
// curve and one duration (iOS's navigation timing: cubic-bezier(.32,.72,0,1)).
// There are no CSS transitions on the layers or the sheet: a second system on
// the same property is what made a push and its parallax drift apart, a
// released swipe snap, and a dragged sheet jump before it left.
//
// A pushed screen slides in from the right while the one underneath parallaxes
// 30% left; back reverses it; an edge-swipe drags both with the finger and the
// release finishes the remaining distance at the same pace.
import type { TransitionConfig } from 'svelte/transition'
import { nav, SCREEN_MS } from './nav.svelte'

export { SCREEN_MS }
export const SCREEN_EASING = 'cubic-bezier(.32, .72, 0, 1)'
/** A release never finishes faster than this, so a short remainder still reads as motion. */
const MIN_MS = 120
/** How far the covered screen slides under the one pushed over it (percent). */
const PARALLAX = 30
/** Distance from the left edge where a back-swipe may start (px). */
const EDGE = 20
/** Release past this fraction of the width — or flick faster than FLICK — pops. */
const COMMIT = 0.35
const FLICK = 0.5 // px per ms

const AT_REST = 'translate3d(0, 0, 0)'
const UNDER = `translate3d(-${PARALLAX}%, 0, 0)`
const OFF_RIGHT = 'translate3d(100%, 0, 0)'
const OFF_BOTTOM = 'translate3d(0, 100%, 0)'

export function reducedMotion(): boolean {
  return typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches
}

/** How long the remaining `fraction` (0…1) of a move takes, at the full move's pace. */
export function remaining(fraction: number): number {
  if (reducedMotion()) return 0
  return Math.max(MIN_MS, Math.round(SCREEN_MS * Math.min(1, Math.max(0, fraction))))
}

/** The one animation each element may be running; a new move replaces it. */
const running = new WeakMap<Element, Animation>()

/**
 * Slide `node` from one transform to another. `hold` keeps the end state
 * applied afterwards (a leaving element, which has no resting style to fall
 * back on); otherwise the animation is dropped once it ends and the element's
 * own stylesheet value — which must equal `to` — takes over without a jump.
 * `will-change` is set only for the duration of the move.
 */
export function move(node: HTMLElement, from: string, to: string, duration: number, options: { hold?: boolean } = {}): Animation | null {
  running.get(node)?.cancel()
  if (duration <= 0 || typeof node.animate !== 'function') return null
  node.style.willChange = 'transform'
  const animation = node.animate([{ transform: from }, { transform: to }], { duration, easing: SCREEN_EASING, fill: 'both' })
  running.set(node, animation)
  const settle = () => {
    if (running.get(node) !== animation) return
    running.delete(node)
    node.style.willChange = ''
  }
  animation.onfinish = () => { settle(); if (!options.hold) animation.cancel() }
  animation.oncancel = settle
  return animation
}

/** Where `node` is right now, as a transform — mid-move, mid-drag or at rest. */
export function currentTransform(node: HTMLElement): string {
  const value = getComputedStyle(node).transform
  return !value || value === 'none' ? AT_REST : value
}

/** The point a committed swipe handed the pop over at (0…1), read by every layer moving in that pop. */
let handoff = 0
function takeHandoff(): number {
  const value = handoff
  if (value) requestAnimationFrame(() => (handoff = 0))
  return value
}

// ── the screen stack ───────────────────────────────────────────────────────

/** A screen entering the stack: in from the right (push) or shown at once (pop). */
export function screenIn(node: HTMLElement): TransitionConfig {
  if (nav.direction !== 'push') return { duration: 0 }
  const duration = remaining(1)
  move(node, OFF_RIGHT, AT_REST, duration)
  return { duration }
}

/**
 * A screen leaving the stack: out to the right, from wherever it is (a swipe,
 * a move still running). Popping to the root removes the screens that were
 * already covered at once — only the top one is seen leaving, as on iOS.
 */
export function screenOut(node: HTMLElement): TransitionConfig {
  if (nav.direction !== 'pop' || !node.classList.contains('is-top')) return { duration: 0 }
  const from = takeHandoff()
  const duration = remaining(1 - from)
  // Gone as far as input goes: the leaving screen still covers the one it
  // reveals for the length of the outro, and a tap on it (a second back, a
  // link) must reach nothing. `inert` takes it out of hit-testing, focus and
  // the accessibility tree; the class is for the stylesheet and the swipe.
  node.classList.add('is-leaving')
  node.inert = true
  move(node, from ? `translate3d(${from * 100}%, 0, 0)` : currentTransform(node), OFF_RIGHT, duration, { hold: true })
  nav.left(duration)
  return { duration }
}

/**
 * Svelte action for a layer that stays mounted while its role changes: it
 * parallaxes under a push and comes back on a pop, in step with the screen
 * sliding over or off it (same frame, same duration, same curve).
 */
export function layerMotion(node: HTMLElement, under: boolean): { update: (under: boolean) => void } {
  let was = under
  return {
    update(next: boolean) {
      if (next === was) return
      const midMove = running.has(node) ? currentTransform(node) : null
      was = next
      if (next) {
        move(node, midMove ?? AT_REST, UNDER, remaining(1))
      } else {
        const from = takeHandoff()
        move(node, from ? `translate3d(${-PARALLAX * (1 - from)}%, 0, 0)` : midMove ?? UNDER, AT_REST, remaining(1 - from))
      }
    },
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

  const layers = () => ({
    top: node.querySelector<HTMLElement>('.mobile-layer.is-top'),
    under: [...node.querySelectorAll<HTMLElement>('.mobile-layer.is-under')].at(-1),
  })
  const reset = () => { tracking = false; claimed = false; nav.dragging = false; nav.drag = 0 }

  /** The finger let go short of a pop: both layers ease back to rest. */
  const settleBack = (progress: number) => {
    const { top, under } = layers()
    const duration = remaining(progress)
    if (top) move(top, `translate3d(${progress * 100}%, 0, 0)`, AT_REST, duration)
    if (under) move(under, `translate3d(${-PARALLAX * (1 - progress)}%, 0, 0)`, UNDER, duration)
    reset()
  }

  const down = (event: TouchEvent) => {
    reset()
    const touch = event.touches[0]
    if (!touch || event.touches.length > 1 || !nav.depth) return
    // A pop is still playing out: the screen it revealed is not up for a
    // swipe until the one leaving has gone (a push still settling is — see move_).
    if (nav.leaving) return
    if (touch.clientX > EDGE) return
    const target = event.target as Element | null
    if (target?.closest('.mobile-hnote-canvas, .mobile-backdrop, .mobile-page-manager')) return
    width = node.getBoundingClientRect().width || window.innerWidth
    startX = lastX = touch.clientX
    startY = touch.clientY
    lastAt = event.timeStamp
    tracking = true
  }

  const move_ = (event: TouchEvent) => {
    if (!tracking) return
    const touch = event.touches[0]
    if (!touch) return
    const dx = touch.clientX - startX, dy = touch.clientY - startY
    if (!claimed) {
      // Vertical first: leave it to the list or the editor.
      if (Math.abs(dy) > Math.abs(dx) && Math.abs(dy) > 8) { tracking = false; return }
      if (dx < 8) return
      claimed = true
      // The finger owns the layers now: a push still settling hands over to it.
      const { top, under } = layers()
      if (top) running.get(top)?.cancel()
      if (under) running.get(under)?.cancel()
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
    if (progress > COMMIT || velocity > FLICK) {
      // screenOut / layerMotion pick the pop up from here, in the same frame.
      handoff = progress
      reset()
      nav.back()
    } else {
      settleBack(progress)
    }
  }

  const cancel = () => { if (claimed) settleBack(nav.drag); else reset() }

  node.addEventListener('touchstart', down, { passive: true })
  node.addEventListener('touchmove', move_, { passive: false })
  node.addEventListener('touchend', up)
  node.addEventListener('touchcancel', cancel)
  return {
    destroy: () => {
      node.removeEventListener('touchstart', down)
      node.removeEventListener('touchmove', move_)
      node.removeEventListener('touchend', up)
      node.removeEventListener('touchcancel', cancel)
    },
  }
}

// ── bottom sheets ──────────────────────────────────────────────────────────

/** A sheet rising from the bottom edge (its own height, so any sheet starts fully off-screen). */
export function sheetIn(node: HTMLElement): TransitionConfig {
  const duration = remaining(1)
  move(node, OFF_BOTTOM, AT_REST, duration)
  return { duration }
}

/** A sheet leaving downwards from wherever it is — at rest, or where a drag let go of it. */
export function sheetOut(node: HTMLElement, offset: () => number): TransitionConfig {
  const height = node.offsetHeight || 1
  const from = Math.min(1, Math.max(0, offset() / height))
  const duration = remaining(1 - from)
  move(node, `translate3d(0, ${from * 100}%, 0)`, OFF_BOTTOM, duration, { hold: true })
  return { duration }
}

/** A dragged sheet released short of dismissal: back up at the shared pace. */
export function sheetSettle(node: HTMLElement, offset: number): void {
  const height = node.offsetHeight || 1
  move(node, `translate3d(0, ${offset}px, 0)`, AT_REST, remaining(offset / height))
}

/** The finger took hold of a sheet: whatever it was doing stops under it. */
export function sheetGrab(node: HTMLElement): void {
  running.get(node)?.cancel()
}

/** The backdrop dims and clears on the same clock as the sheet it holds (use as `in:` / `out:`). */
export function backdropFade(node: HTMLElement, _params: unknown, { direction }: { direction: 'in' | 'out' | 'both' }): TransitionConfig {
  const duration = remaining(1)
  if (duration > 0 && typeof node.animate === 'function') {
    const frames = direction === 'out' ? [{ opacity: 1 }, { opacity: 0 }] : [{ opacity: 0 }, { opacity: 1 }]
    node.animate(frames, { duration, easing: SCREEN_EASING, fill: 'both' })
  }
  return { duration }
}
