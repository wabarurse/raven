<script lang="ts">
  // Bottom-right toasts in the look of v1's sonner (`richColors`).
  import { CircleCheck, CircleX, Info } from '@lucide/svelte'
  import { toasts } from '../lib/toast.svelte'

  const TONE = {
    success: 'border-green-900 bg-green-950 text-green-300',
    error: 'border-red-900 bg-red-950 text-red-300',
    info: 'border-neutral-800 bg-neutral-900 text-neutral-200',
  }
</script>

<ol class="fixed right-8 bottom-8 z-[200] flex w-[356px] flex-col gap-2" aria-live="polite">
  {#each toasts.items as item (item.id)}
    <li class="flex items-center gap-2 rounded-lg border p-4 text-[13px] shadow-lg {TONE[item.kind]}" role={item.kind === 'error' ? 'alert' : 'status'}>
      {#if item.kind === 'success'}<CircleCheck size={16} />{:else if item.kind === 'error'}<CircleX size={16} />{:else}<Info size={16} />{/if}
      <span class="flex-1">{item.message}</span>
      <button type="button" class="text-xs opacity-60 hover:opacity-100" aria-label="Dismiss" onclick={() => toasts.dismiss(item.id)}>×</button>
    </li>
  {/each}
</ol>
