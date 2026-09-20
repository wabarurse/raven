// Long-press for row actions (instead of a tiny "…" on every row).
//  - `longPress` is a Svelte action for this app's own rows;
//  - `installRowLongPress` does the same for the shared explorer's rows: a
//    long-press opens the row's own "…" menu (hidden by mobile.css).
// Either way the tap that ends a long-press doesn't also open the row.

const HOLD_MS = 500
const SLOP = 10

function track(target: EventTarget, onHold: (row: Element) => void, rowFor: (event: TouchEvent) => Element | null): () => void {
  let timer: ReturnType<typeof setTimeout> | undefined
  let start: { x: number; y: number } | null = null
  let fired = false
  /** The row and moment a long-press ended: only a click on that row right after it is the same tap. */
  let pressed: Element | null = null
  let endedAt = 0
  const cancel = () => { clearTimeout(timer); start = null }
  const end = () => {
    cancel()
    if (fired) { fired = false; endedAt = Date.now() }
  }
  const down = (event: Event) => {
    const touch = (event as TouchEvent).touches[0]
    const row = rowFor(event as TouchEvent)
    fired = false
    pressed = row
    if (!row || !touch) return
    start = { x: touch.clientX, y: touch.clientY }
    // Run the action first: it may itself click the row's "…" button, and
    // only the tap that ends this press should be swallowed.
    timer = setTimeout(() => { start = null; navigator.vibrate?.(10); onHold(row); fired = true }, HOLD_MS)
  }
  const move = (event: Event) => {
    const touch = (event as TouchEvent).touches[0]
    if (start && touch && Math.hypot(touch.clientX - start.x, touch.clientY - start.y) > SLOP) cancel()
  }
  const click = (event: Event) => {
    const target = event.target as Element | null
    if (Date.now() - endedAt > 400 || !pressed?.contains(target) || target?.closest('[role="menu"]')) return
    endedAt = 0
    event.preventDefault()
    event.stopPropagation()
  }
  target.addEventListener('touchstart', down, { passive: true })
  target.addEventListener('touchmove', move, { passive: true })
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
