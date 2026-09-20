// Scroll restoration for the list screens: going back to a list should return
// you where you were, not to the top. `nav.scroll` holds the offset per list
// (keyed by the caller) across the screen's unmount and remount.
import { nav } from './nav.svelte'

export function keepScroll(node: HTMLElement, options: { key: string; scroller: string }): {
  update: (next: { key: string; scroller: string }) => void
  destroy: () => void
} {
  let opts = options
  let el: HTMLElement | null = null
  let frame = 0

  const save = () => { if (el) nav.rememberScroll(opts.key, el.scrollTop) }

  // The list renders asynchronously (its query resolves after mount), so keep
  // re-applying the remembered offset until the content is tall enough for it.
  let attempts = 0
  const restore = () => {
    el = node.querySelector<HTMLElement>(opts.scroller)
    const wanted = nav.takeScroll(opts.key)
    if (el) {
      el.scrollTop = wanted
      el.addEventListener('scroll', save, { passive: true })
      if (Math.abs(el.scrollTop - wanted) < 1 || wanted === 0) return
      el.removeEventListener('scroll', save)
    }
    if (attempts++ < 30) frame = requestAnimationFrame(restore)
  }
  frame = requestAnimationFrame(restore)

  return {
    update: (next) => { opts = next },
    destroy: () => {
      cancelAnimationFrame(frame)
      save()
      el?.removeEventListener('scroll', save)
    },
  }
}
