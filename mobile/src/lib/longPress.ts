// Row actions on a phone, where there is no hover to reveal a "…" button.
//  - `longPress` is a Svelte action for this app's own rows;
//  - `installRowLongPress` does the same for the shared explorer's rows: a
//    long-press opens the row's own "…" menu (hidden by mobile.css).
// Either way the tap that ends a long-press doesn't also open the row.
//
// Two things make the gesture findable rather than a secret: the row fills in
// under the finger while the press builds (`.is-pressing`, animated in
// mobile.css) and taps back when it fires, and a short swipe left opens the
// same actions — the affordance people try first.
import { impact } from './haptics'
import { isPalmTouch } from './penPriority'

const HOLD_MS = 500
const SLOP = 10
/** Leftward travel that opens the row's actions. */
const SWIPE = 56

function track(target: EventTarget, onHold: (row: Element) => void, rowFor: (event: TouchEvent) => Element | null): () => void {
  let timer: ReturnType<typeof setTimeout> | undefined
  let start: { x: number; y: number } | null = null
  let fired = false
  let swiping: HTMLElement | null = null
  /** The row and moment a long-press ended: only a click on that row right after it is the same tap. */
  let pressed: Element | null = null
  let endedAt = 0
  const release = () => {
    pressed?.classList.remove('is-pressing')
    if (swiping) { swiping.style.removeProperty('--swipe'); swiping.classList.remove('is-swiping') }
    swiping = null
  }
  const cancel = () => { clearTimeout(timer); start = null; release() }
  const end = () => {
    cancel()
    if (fired) { fired = false; endedAt = Date.now() }
  }
  const down = (event: Event) => {
    const touches = (event as TouchEvent).touches
    // Pen priority: a long-press is one steady contact. A second contact — or
    // any non-pen touch while an Apple Pencil is down (a resting palm) — ends
    // the press instead of starting one; a pencil landing does the same to a
    // finger's press.
    if (touches.length !== 1 || isPalmTouch(event as TouchEvent)) { cancel(); return }
    const touch = touches[0]
    const row = rowFor(event as TouchEvent)
    fired = false
    pressed = row
    if (!row || !touch) return
    start = { x: touch.clientX, y: touch.clientY }
    row.classList.add('is-pressing')
    // Run the action first: it may itself click the row's "…" button, and
    // only the tap that ends this press should be swallowed.
    timer = setTimeout(() => { start = null; release(); impact('medium'); onHold(row); fired = true }, HOLD_MS)
  }
  const move = (event: Event) => {
    const touch = (event as TouchEvent).touches[0]
    if (!start || !touch) return
    const dx = touch.clientX - start.x, dy = touch.clientY - start.y
    // A swipe left is the discoverable way in; anything else cancels the press.
    if (!swiping && dx < -SLOP && Math.abs(dx) > Math.abs(dy) && pressed instanceof HTMLElement) {
      clearTimeout(timer)
      pressed.classList.remove('is-pressing')
      swiping = pressed
      swiping.classList.add('is-swiping')
    }
    if (swiping) {
      if ((event as TouchEvent).cancelable) event.preventDefault()
      swiping.style.setProperty('--swipe', `${Math.max(-96, Math.min(0, dx))}px`)
      if (dx <= -SWIPE) {
        const row = swiping
        release()
        clearTimeout(timer)
        start = null
        impact('light')
        onHold(row)
        fired = true
      }
      return
    }
    if (Math.hypot(dx, dy) > SLOP) cancel()
  }
  const click = (event: Event) => {
    const target = event.target as Element | null
    if (Date.now() - endedAt > 400 || !pressed?.contains(target) || target?.closest('[role="menu"]')) return
    endedAt = 0
    event.preventDefault()
    event.stopPropagation()
  }
  target.addEventListener('touchstart', down, { passive: true })
  target.addEventListener('touchmove', move, { passive: false })
  target.addEventListener('touchend', end)
  target.addEventListener('touchcancel', end)
  target.addEventListener('click', click, true)
  return () => {
    cancel()
    target.removeEventListener('touchstart', down)
    target.removeEventListener('touchmove', move)
    target.removeEventListener('touchend', end)
    target.removeEventListener('touchcancel', end)
    target.removeEventListener('click', click, true)
  }
}

/** Svelte action: call `onHold` after a steady long-press on the element. */
export function longPress(node: HTMLElement, onHold: () => void) {
  let handler = onHold
  const off = track(node, () => handler(), () => node)
  return { update: (next: () => void) => { handler = next }, destroy: off }
}

/** Long-press a shared explorer row (notes, attachments) → open its "…" menu. */
export function installRowLongPress(): () => void {
  return track(document, (row) => row.querySelector<HTMLButtonElement>('.knowledge-file-more')?.click(),
    (event) => (event.target as Element | null)?.closest?.('.knowledge-file-row, .attachment-file-row') ?? null)
}

/** Long-press a table cell in a note → the cell's row/column menu (the widget's `contextmenu`, an action sheet here). */
export function installTableCellLongPress(): () => void {
  return track(document, (cell) => cell.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })),
    (event) => (event.target as Element | null)?.closest?.('.notes-table-widget td, .notes-table-widget th') ?? null)
}
