// Palm rejection for the web half of the handwriting screen. While an Apple
// Pencil is on the glass, a resting palm is just another touch to WebKit: it
// long-presses into the select/callout menu, pinches, and taps toolbar
// buttons. Pen priority: while a pen is down, every non-pen touch/pointer is
// swallowed before it does anything.
//
// "Pen down" comes from two places: pen pointers/touches the webview itself
// sees (`pointerType === 'pen'`, WebKit's `Touch.touchType === 'stylus'`), and
// the native PencilKit view's own pencil contact (it sits over the webview, so
// the webview never sees those touches) — fed in through `setNativePen`.

/** WebKit's non-standard `Touch.touchType`: `'stylus'` for Apple Pencil, `'direct'` for a finger/palm. */
export const isStylusTouch = (touch: unknown): boolean => (touch as { touchType?: string } | null | undefined)?.touchType === 'stylus'

const touchList = (touches: ArrayLike<unknown> | undefined): unknown[] => Array.from(touches ?? [])
const anyStylus = (touches: ArrayLike<unknown> | undefined): boolean => touchList(touches).some(isStylusTouch)

/**
 * A touch event that came from something other than the pencil while the
 * pencil is (also) down — i.e. a palm or stray finger. A pencil-only event, or
 * a finger with no pencil around, is not a palm.
 */
export function isPalmTouch(event: Pick<TouchEvent, 'touches' | 'changedTouches'>): boolean {
  return anyStylus(event.touches) && !touchList(event.changedTouches).every(isStylusTouch)
}

const TOUCH_EVENTS = ['touchstart', 'touchmove', 'touchend'] as const
const SUPPRESSED_WHILE_PEN = ['contextmenu', 'selectstart', 'gesturestart', 'gesturechange', 'dblclick'] as const

export type PalmGuard = {
  /** The native canvas reported the pencil touching (true) or lifting (false). */
  setNativePen(active: boolean): void
  /** Whether a pen is down, as far as this guard knows. */
  readonly penDown: boolean
  destroy(): void
}

/**
 * Pen priority on `root` (capture phase, so it runs before the screen's own
 * handlers): while a pen is down, non-pen pointers/touches, long-press menus,
 * selection and pinch gestures are cancelled. A click that a palm's touch
 * would produce is swallowed too.
 */
export function installPalmGuard(root: HTMLElement): PalmGuard {
  const pens = new Set<number>()
  let nativePen = false
  let stylusTouches = 0
  /** A palm touch started while the pen was down: its trailing click is not a tap. */
  let swallowClickUntil = 0
  const penDown = () => nativePen || pens.size > 0 || stylusTouches > 0
  const swallow = (event: Event) => {
    if (event.cancelable) event.preventDefault()
    event.stopPropagation()
  }

  const onPointer = (event: Event) => {
    const e = event as PointerEvent
    if (e.pointerType === 'pen') {
      if (e.type === 'pointerdown') pens.add(e.pointerId)
      else if (e.type === 'pointerup' || e.type === 'pointercancel') pens.delete(e.pointerId)
      return
    }
    if (e.type === 'pointerdown' && penDown()) { swallowClickUntil = Date.now() + 600; swallow(e) }
  }
  const onTouch = (event: Event) => {
    const e = event as TouchEvent
    stylusTouches = touchList(e.touches).filter(isStylusTouch).length
    if (penDown() && !touchList(e.changedTouches).every(isStylusTouch)) {
      if (e.type === 'touchstart') swallowClickUntil = Date.now() + 600
      swallow(e)
    }
  }
  const onTouchCancel = (event: Event) => { stylusTouches = touchList((event as TouchEvent).touches).filter(isStylusTouch).length }
  const onSuppressed = (event: Event) => { if (penDown()) swallow(event) }
  const onClick = (event: Event) => { if (Date.now() < swallowClickUntil) { swallowClickUntil = 0; swallow(event) } }

  const pointerTypes = ['pointerdown', 'pointerup', 'pointercancel'] as const
  for (const type of pointerTypes) root.addEventListener(type, onPointer, { capture: true })
  for (const type of TOUCH_EVENTS) root.addEventListener(type, onTouch, { capture: true, passive: false })
  root.addEventListener('touchcancel', onTouchCancel, { capture: true })
  for (const type of SUPPRESSED_WHILE_PEN) root.addEventListener(type, onSuppressed, { capture: true })
  root.addEventListener('click', onClick, { capture: true })

  return {
    setNativePen(active) { nativePen = active },
    get penDown() { return penDown() },
    destroy() {
      for (const type of pointerTypes) root.removeEventListener(type, onPointer, { capture: true })
      for (const type of TOUCH_EVENTS) root.removeEventListener(type, onTouch, { capture: true })
      root.removeEventListener('touchcancel', onTouchCancel, { capture: true })
      for (const type of SUPPRESSED_WHILE_PEN) root.removeEventListener(type, onSuppressed, { capture: true })
      root.removeEventListener('click', onClick, { capture: true })
    },
  }
}
