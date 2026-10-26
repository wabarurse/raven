<script lang="ts">
  import { toasts } from '../lib/toast.svelte'
</script>

<div class="knowledge-toasts" aria-live="polite">
  {#each toasts.items as item (item.id)}
    <div class="knowledge-toast is-{item.kind}" role={item.kind === 'error' ? 'alert' : 'status'}>
      <span>{item.message}</span>
      <button type="button" aria-label="dismiss" onclick={() => toasts.dismiss(item.id)}>×</button>
    </div>
  {/each}
</div>
