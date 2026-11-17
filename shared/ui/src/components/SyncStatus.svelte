<script lang="ts">
  // The sync status pill: subtle, non-blocking, reserves its row height and
  // never covers data. It also answers "is it syncing?" with something
  // concrete — "Syncing… 24/126" while a delta lands, "Synced · 2m ago"
  // afterwards — plus a thin progress bar the footer positions for itself.
  import { getLastSyncedAt, getSyncError, getSyncProgress, getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'
  import { Cloud, CloudOff, RefreshCw } from '@lucide/svelte'

  let { compact = false }: { compact?: boolean } = $props()

  let status = $state(getSyncStatus())
  let errorKind = $state(getSyncError())
  let progress = $state(getSyncProgress())
  let syncedAt = $state(getLastSyncedAt())
  // Re-read the clock so "2m ago" stops being a lie a minute later.
  let now = $state(Date.now())

  $effect(() => subscribeSyncStatus(() => {
    status = getSyncStatus()
    errorKind = getSyncError()
    progress = getSyncProgress()
    syncedAt = getLastSyncedAt()
  }))
  $effect(() => {
    const handle = setInterval(() => (now = Date.now()), 30_000)
    return () => clearInterval(handle)
  })

  // Every autosave runs the status through pending → pushing → idle within a
  // couple of seconds; shown raw, the pill flips three labels and flashes a
  // progress bar for each save. A transient state only shows once it has
  // lasted a moment; a settled one (idle, error) shows at once.
  const TRANSIENT_MS = 500
  let shown = $state(getSyncStatus())
  $effect(() => {
    const next = status
    if (next === 'idle' || next === 'error') { shown = next; return }
    const handle = setTimeout(() => (shown = next), TRANSIENT_MS)
    return () => clearTimeout(handle)
  })

  const busy = $derived(shown === 'pulling' || shown === 'pushing')
  /** 0…1 while a delta is being applied, or null for an indeterminate bar. */
  const ratio = $derived(busy && progress && progress.total > 0 ? Math.min(1, progress.done / progress.total) : null)

  function ago(at: number, at2: number): string {
    const seconds = Math.max(0, Math.round((at2 - at) / 1000))
    if (seconds < 60) return 'just now'
    const minutes = Math.round(seconds / 60)
    if (minutes < 60) return `${minutes}m ago`
    const hours = Math.round(minutes / 60)
    return hours < 24 ? `${hours}h ago` : `${Math.round(hours / 24)}d ago`
  }

  const label = $derived(
    busy
      ? progress && progress.total > 0 ? `syncing… ${progress.done}/${progress.total}` : 'syncing…'
      // A rejected api token is a Settings problem, not a connectivity one: say so, retrying alone won't fix it.
      : shown === 'error' ? errorKind === 'token' ? 'api token rejected · check settings' : 'saved locally · retry sync'
      : shown === 'pending' ? 'waiting to sync'
      : syncedAt ? `synced · ${ago(syncedAt, now)}`
      : 'synced',
  )
  const Icon = $derived(busy ? RefreshCw : shown === 'error' ? CloudOff : Cloud)
</script>

{#if busy}
  <span class="knowledge-sync-bar" class:is-indeterminate={ratio === null} role="presentation">
    {#if ratio !== null}<span style="width: {Math.round(ratio * 100)}%"></span>{:else}<span></span>{/if}
  </span>
{/if}
<button type="button" aria-label={busy ? 'syncing notes' : 'sync now'} title={label} disabled={busy} onclick={() => void syncNow()}
  class={compact ? 'knowledge-sync' : 'flex items-center gap-1.5 px-3 py-1 text-xs text-neutral-400'}>
  <Icon size={14} class={busy ? 'animate-spin' : ''} /><span role="status">{label}</span>
</button>
