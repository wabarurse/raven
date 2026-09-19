<script lang="ts">
  // A bottom sheet (the Expo app's slide-up panels): grab handle, title,
  // Done, scrollable content; tapping outside closes it.
  import type { Snippet } from 'svelte'

  let { title, onclose, children }: { title: string; onclose: () => void; children: Snippet } = $props()
</script>

<div class="mobile-backdrop" role="presentation" onclick={onclose}>
  <div class="mobile-sheet" role="dialog" aria-label={title} tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') onclose() }}>
    <div class="mobile-sheet-grab" aria-hidden="true"></div>
    <div class="mobile-sheet-header"><h2>{title}</h2><button type="button" class="mobile-text-button" onclick={onclose}>Done</button></div>
    <div class="mobile-sheet-body">{@render children()}</div>
  </div>
</div>
