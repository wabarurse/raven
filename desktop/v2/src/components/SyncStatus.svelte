<script lang="ts">
  // Subtle, non-blocking sync indicator: a status dot + one word, and a
  // click to sync now. Never an obstructive spinner over the data.
  import { getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'
  import { RefreshCw } from '@lucide/svelte'

  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => (status = getSyncStatus())))

  const busy = $derived(status === 'pulling' || status === 'pushing')
  const label = $derived(busy ? 'syncing…' : status === 'error' ? 'saved locally · retry sync' : status === 'pending' ? 'waiting to sync' : 'synced')
</script>

<button
  type="button"
  class="text-button sync-status"
  aria-label={busy ? 'Syncing notes' : 'Sync now'}
  title={label}
  disabled={busy}
  onclick={() => void syncNow()}
>
  {#if busy}<RefreshCw size={12} class="spin" />{:else}<span class="status-dot" class:live={status === 'idle'} class:error={status === 'error'}></span>{/if}
  <span role="status">{label}</span>
</button>
