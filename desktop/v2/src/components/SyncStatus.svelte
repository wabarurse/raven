<script lang="ts">
  // v1's SyncStatusPill: subtle, non-blocking, reserves its row height and
  // only shows text while a pull/push is in flight — never a spinner over data.
  import { getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'
  import { Cloud, CloudOff, RefreshCw } from '@lucide/svelte'

  let { compact = false }: { compact?: boolean } = $props()

  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => (status = getSyncStatus())))

  const busy = $derived(status === 'pulling' || status === 'pushing')
  const label = $derived(busy ? 'Syncing…' : status === 'error' ? 'Saved locally · Retry sync' : status === 'pending' ? 'Waiting to sync' : 'Synced')
  const Icon = $derived(busy ? RefreshCw : status === 'error' ? CloudOff : Cloud)
</script>

<button type="button" aria-label={busy ? 'Syncing notes' : 'Sync now'} title={label} disabled={busy} onclick={() => void syncNow()}
  class={compact ? 'knowledge-sync' : 'flex items-center gap-1.5 px-3 py-1 text-xs text-neutral-400'}>
  <Icon size={14} class={busy ? 'animate-spin' : ''} /><span role="status">{label}</span>
</button>
