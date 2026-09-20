<script lang="ts">
  // A bottom sheet (the Expo app's slide-up panels): grab handle, title,
  // Done, scrollable content. It fades its backdrop in and slides up, and the
  // grab handle drags it back down — a sheet that only ever appears and
  // disappears feels like a web page, not an app.
  import type { Snippet } from 'svelte'
  import { fade, fly } from 'svelte/transition'
  import { SCREEN_MS, screenEasing } from '../lib/screenTransition'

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
    // Past a third of its own height, or it springs back.
    if (offset > (panel?.offsetHeight ?? 320) / 3) onclose()
    else offset = 0
  }
</script>

<div class="mobile-backdrop" role="presentation" onclick={onclose} transition:fade={{ duration: 160 }}>
  <div
    bind:this={panel}
    class="mobile-sheet"
    class:is-dragging={dragging}
    style="transform: translate3d(0, {offset}px, 0)"
    role="dialog"
    aria-label={title}
    tabindex="-1"
    transition:fly={{ y: 400, duration: SCREEN_MS, easing: screenEasing, opacity: 1 }}
    onclick={(e) => e.stopPropagation()}
    onkeydown={(e) => { if (e.key === 'Escape') onclose() }}
  >
    <!-- The grab area drags the sheet down; the body below it still scrolls. -->
    <!-- svelte-ignore a11y_no_static_element_interactions -->
    <div class="mobile-sheet-grip" ontouchstart={down} ontouchmove={move} ontouchend={up} ontouchcancel={up}>
      <div class="mobile-sheet-grab" aria-hidden="true"></div>
      <div class="mobile-sheet-header">
        <div><h2>{title}</h2>{#if message}<p class="mobile-muted">{message}</p>{/if}</div>
        <button type="button" class="mobile-text-button" onclick={onclose}>Done</button>
      </div>
    </div>
    <div class="mobile-sheet-body">{@render children()}</div>
  </div>
</div>
