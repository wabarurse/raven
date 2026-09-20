// Pull-to-refresh for the two list screens, so "is it syncing?" has an answer
// the user can ask for. A Svelte action on the screen: it watches touches that
// begin while the list inside it is already scrolled to the top, reports how
// far the finger has pulled, and runs `onrefresh` when released past the
// trigger distance. The screen draws the spinner itself from `onpull`.
export type PullToRefreshOptions = {
  /** The scroll container inside the node, as a CSS selector. */
  scroller: string
  /** 0…1+ — how far the finger has pulled relative to the trigger distance. */
  onpull: (progress: number) => void
  onrefresh: () => void
}

/** Finger travel that arms the refresh (px). */
const DISTANCE = 72
/** Beyond this the rubber band stops giving, as iOS does. */
const MAX = 1.4

export function pullToRefresh(node: HTMLElement, options: PullToRefreshOptions): {
  update: (next: PullToRefreshOptions) => void
  destroy: () => void
} {
  let opts = options
  let scroller: HTMLElement | null = null
  let startY = 0
  let pulling = false

  const down = (event: TouchEvent) => {
    pulling = false
    const touch = event.touches[0]
    if (!touch || event.touches.length > 1) return
    const target = (event.target as Element | null)?.closest<HTMLElement>(opts.scroller)
    if (!target || target.scrollTop > 0) return
    scroller = target
    startY = touch.clientY
    pulling = true
  }

  const move = (event: TouchEvent) => {
    if (!pulling) return
    const touch = event.touches[0]
    if (!touch) return
    // The list took over (the finger went up, or it scrolled away from the top).
    if ((scroller?.scrollTop ?? 0) > 0) { stop(); return }
    const dy = touch.clientY - startY
    if (dy <= 0) { opts.onpull(0); return }
    if (event.cancelable) event.preventDefault()
    opts.onpull(Math.min(MAX, dy / DISTANCE))
  }

  const up = (event: TouchEvent) => {
    if (!pulling) return
    const touch = event.changedTouches?.[0]
    const dy = touch ? touch.clientY - startY : 0
    stop()
    if (dy >= DISTANCE) opts.onrefresh()
  }

  function stop() {
    pulling = false
    scroller = null
    opts.onpull(0)
  }

  node.addEventListener('touchstart', down, { passive: true })
  node.addEventListener('touchmove', move, { passive: false })
  node.addEventListener('touchend', up)
  node.addEventListener('touchcancel', stop)
  return {
    update: (next) => { opts = next },
    destroy: () => {
      node.removeEventListener('touchstart', down)
      node.removeEventListener('touchmove', move)
      node.removeEventListener('touchend', up)
      node.removeEventListener('touchcancel', stop)
    },
  }
}
