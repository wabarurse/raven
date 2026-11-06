<script lang="ts">
  // A bottom sheet (the Expo app's slide-up panels): grab handle, title,
  // Done, scrollable content. It fades its backdrop in and slides up, and the
  // grab handle drags it back down — a sheet that only ever appears and
  // disappears feels like a web page, not an app.
  //
  // Every move (in, out, the settle after a short drag) is one animation on
  // the shared screen clock (src/lib/screenTransition.ts); the drag itself
  // sets the transform inline under the finger.
  import type { Snippet } from 'svelte'
  import { backdropFade, sheetGrab, sheetIn, sheetOut, sheetSettle } from '../lib/screenTransition'

  let { title, message, onclose, children }: {
    title: string
    /** A line under the title — a destructive confirmation's explanation. */
    message?: string
    onclose: () => void
    children: Snippet
  } = $props()

  /** How far the sheet has been dragged down, in px. */
  let offset = $state(0)
  let dragging = $state(false)
  let panel: HTMLDivElement | undefined = $state()
  let startY = 0

  function down(event: TouchEvent) {
    const touch = event.touches[0]
    if (!touch) return
    startY = touch.clientY
    dragging = true
    if (panel) sheetGrab(panel)
  }
  function move(event: TouchEvent) {
    const touch = event.touches[0]
    if (!dragging || !touch) return
    if (event.cancelable) event.preventDefault()
    offset = Math.max(0, touch.clientY - startY)
  }
  function up() {
    if (!dragging) return
    dragging = false
    // Past a third of its own height, or it eases back. `offset` is left in
    // place on a close so the out transition can leave from there.
    if (offset > (panel?.offsetHeight ?? 320) / 3) onclose()
    else { if (panel) sheetSettle(panel, offset); offset = 0 }
  }
</script>

<div class="mobile-backdrop" role="presentation" onclick={onclose} in:backdropFade out:backdropFade>
  <div
    bind:this={panel}
    class="mobile-sheet"
    style="transform: translate3d(0, {offset}px, 0)"
    role="dialog"
    aria-label={title}
    tabindex="-1"
    in:sheetIn
    out:sheetOut={() => offset}
    onclick={(e) => e.stopPropagation()}
    onkeydown={(e) => { if (e.key === 'Escape') onclose() }}
  >
    <!-- The grab area drags the sheet down; the body below it still scrolls. -->
    <!-- svelte-ignore a11y_no_static_element_interactions -->
    <div class="mobile-sheet-grip" ontouchstart={down} ontouchmove={move} ontouchend={up} ontouchcancel={up}>
      <div class="mobile-sheet-grab" aria-hidden="true"></div>
      <div class="mobile-sheet-header">
        <div><h2>{title}</h2>{#if message}<p class="mobile-muted">{message}</p>{/if}</div>
        <button type="button" class="mobile-text-button" onclick={onclose}>done</button>
      </div>
    </div>
    <div class="mobile-sheet-body">{@render children()}</div>
  </div>
</div>
