<script lang="ts">
  // A bottom sheet (the Expo app's slide-up Modal panels): a titled header
  // with Done, scrollable content, tap outside to close.
  import type { Snippet } from 'svelte'

  let { title, onclose, children, side = false }: { title: string; onclose: () => void; children: Snippet; side?: boolean } = $props()
</script>

<div class="mobile-backdrop" class:is-side={side} role="presentation" onclick={onclose}>
  <div class="mobile-sheet" class:is-drawer={side} role="dialog" aria-label={title} tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') onclose() }}>
    {#if !side}
      <div class="mobile-sheet-header"><h2>{title}</h2><button type="button" class="mobile-text-button" onclick={onclose}>Done</button></div>
    {/if}
    <div class="mobile-sheet-body">{@render children()}</div>
  </div>
</div>
