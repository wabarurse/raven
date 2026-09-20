<script lang="ts">
  // The bottom action sheet behind actionSheet.choose() (Alert / ActionSheetIOS in the Expo app).
  import { actionSheet } from '../lib/actionSheet.svelte'
  const request = $derived(actionSheet.current)
</script>

{#if request}
  <div class="mobile-backdrop" role="presentation" onclick={() => actionSheet.close(-1)}>
    <div class="mobile-action-sheet" role="dialog" aria-label={request.title ?? 'Actions'} tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') actionSheet.close(-1) }}>
      {#if request.title || request.message}
        <div class="mobile-action-sheet-head">{#if request.title}<strong>{request.title}</strong>{/if}{#if request.message}<p>{request.message}</p>{/if}</div>
      {/if}
      {#each request.options as option, i (i)}
        <button type="button" class:is-destructive={option.destructive} disabled={option.disabled} onclick={() => actionSheet.close(i)}>{option.text}</button>
      {/each}
      <button type="button" class="is-cancel" onclick={() => actionSheet.close(-1)}>Cancel</button>
    </div>
  </div>
{/if}
