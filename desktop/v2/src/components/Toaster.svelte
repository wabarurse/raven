<script lang="ts">
  import { X } from '@lucide/svelte'
  import { toasts } from '../lib/toast.svelte'
</script>

<div class="toaster" aria-live="polite">
  {#each toasts.items as item (item.id)}
    <div class="notice toast" class:error={item.kind === 'error'} class:success={item.kind === 'success'} role={item.kind === 'error' ? 'alert' : 'status'}>
      <span>{item.message}</span>
      <button type="button" class="icon-button" aria-label="Dismiss" onclick={() => toasts.dismiss(item.id)}><X size={12} /></button>
    </div>
  {/each}
</div>
