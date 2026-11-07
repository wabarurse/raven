<script lang="ts">
  // Everything behind actionSheet.choose() — row actions, the notebook menu,
  // destructive confirmations — in the app's own bottom sheet, so there is one
  // sheet in the app rather than a native action sheet and an alert as well.
  import { actionSheet } from '../lib/actionSheet.svelte'
  import Sheet from './Sheet.svelte'

  const request = $derived(actionSheet.current)
</script>

{#if request}
  <Sheet title={request.title ?? 'actions'} message={request.message} onclose={() => actionSheet.close(-1)}>
    {#each request.options as option, i (i)}
      <button type="button" class="mobile-row" class:is-destructive={option.destructive} disabled={option.disabled} onclick={() => actionSheet.close(i)}>{option.text}</button>
    {/each}
  </Sheet>
{/if}
