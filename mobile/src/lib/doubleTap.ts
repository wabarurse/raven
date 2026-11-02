// Double-tap on a note's text → `onDoubleTap` (the note screen switches from
// reading view to editing). Built from raw touch events rather than `dblclick`,
// which iOS only fires with zoom enabled; the viewport pins the scale
// (`user-scalable=no`) and `touch-action: manipulation` (mobile.css) stops
// WebKit from waiting on or zooming for a second tap.
//
// A double tap only counts when it can't be mistaken for something else:
//  - both taps are short and still (a scroll, a drag or a held press is not one);
//  - they land close together in time and place;
//  - neither starts on something that already answers a tap (links, wiki links,
//    checkboxes, embeds, tables, buttons, inputs);
//  - no text is selected when the first tap lands (the user is adjusting a
//    selection with the handles, not asking to edit).
// `enabled()` is read at the second tap, so the caller can say "reading view only".

/** Longest gap between the two taps. */
export const DOUBLE_TAP_MS = 300
/** Furthest a finger may travel inside one tap, and the second tap from the first. */
export const TAP_SLOP = 12
/** Longest a single tap may last (longer is a press). */
const TAP_MAX_MS = 350

/** Anything that already has its own tap meaning. */
export const INTERACTIVE = [
  'a', 'button', 'input', 'textarea', 'select', 'label', 'summary', 'img', 'video', 'canvas', 'audio',
  '[role="button"]', '[role="link"]', '[role="checkbox"]', '[contenteditable="true"]',
  '[data-href]', '[data-wikilink-target]', '.cm-link', '.cm-wikilink', '.cm-md-link-source',
  '.cm-task-checkbox', '.cm-file-embed', '.cm-file-embed-block', '.notes-table-widget', '.notes-transclusion',
].join(',')

type Options = {
  onDoubleTap: () => void
  /** Checked when the second tap lands. */
  enabled: () => boolean
}

type Tap = { x: number; y: number; at: number }

export function installDoubleTap(node: HTMLElement, { onDoubleTap, enabled }: Options): () => void {
  let down: (Tap & { target: Element | null; blocked: boolean }) | null = null
  let previous: Tap | null = null

  const hasSelection = () => {
    const selection = node.ownerDocument.getSelection()
    return !!selection && !selection.isCollapsed && selection.toString() !== ''
  }
  const onStart = (event: Event) => {
    const touches = (event as TouchEvent).touches
    // A second finger (pinch) is never a tap.
    if (!touches || touches.length !== 1) { down = null; previous = null; return }
    const target = event.target instanceof Element ? event.target : null
    down = {
      x: touches[0].clientX, y: touches[0].clientY, at: Date.now(), target,
      blocked: !!target?.closest(INTERACTIVE) || (!previous && hasSelection()),
    }
    if (down.blocked) previous = null
  }
  const onMove = (event: Event) => {
    const touch = (event as TouchEvent).touches?.[0]
    if (!down || !touch) return
    if (Math.hypot(touch.clientX - down.x, touch.clientY - down.y) > TAP_SLOP) { down = null; previous = null }
  }
  const onEnd = () => {
    const tap = down
    down = null
    if (!tap || tap.blocked) { previous = null; return }
    const now = Date.now()
    if (now - tap.at > TAP_MAX_MS) { previous = null; return }
    if (previous && tap.at - previous.at <= DOUBLE_TAP_MS && Math.hypot(tap.x - previous.x, tap.y - previous.y) <= TAP_SLOP * 3) {
      previous = null
      if (enabled()) onDoubleTap()
      return
    }
    previous = { x: tap.x, y: tap.y, at: tap.at }
  }
  const reset = () => { down = null; previous = null }

  node.addEventListener('touchstart', onStart, { passive: true })
  node.addEventListener('touchmove', onMove, { passive: true })
  node.addEventListener('touchend', onEnd)
  node.addEventListener('touchcancel', reset)
  // A scroll anywhere inside (the editor's own scroller) cancels a pending first tap.
  node.addEventListener('scroll', reset, { capture: true, passive: true })
  return () => {
    node.removeEventListener('touchstart', onStart)
    node.removeEventListener('touchmove', onMove)
    node.removeEventListener('touchend', onEnd)
    node.removeEventListener('touchcancel', reset)
    node.removeEventListener('scroll', reset, { capture: true })
  }
}
