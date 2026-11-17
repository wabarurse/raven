<script lang="ts">
  // The Handwritten footer's sync pill. Same shape, icons and wording as the
  // notes one (shared/ui SyncStatus) — only the state behind it differs, since
  // handwritten notes push through their own local-first store.
  import { Cloud, CloudOff, RefreshCw } from '@lucide/svelte'
  import { hnoteSync, syncLabel, useSyncStatus } from '../hnotes/data.svelte'

  const status = useSyncStatus()
  let now = $state(Date.now())
  $effect(() => {
    const handle = setInterval(() => (now = Date.now()), 30_000)
    return () => clearInterval(handle)
  })

  const busy = $derived(!!status.data?.syncing)
  const failed = $derived(hnoteSync.failed)
  const pushedAt = $derived(status.data?.lastPushAt ? Date.parse(status.data.lastPushAt) : null)

  function ago(at: number, at2: number): string {
    const seconds = Math.max(0, Math.round((at2 - at) / 1000))
    if (seconds < 60) return 'just now'
    const minutes = Math.round(seconds / 60)
    if (minutes < 60) return `${minutes}m ago`
    const hours = Math.round(minutes / 60)
    return hours < 24 ? `${hours}h ago` : `${Math.round(hours / 24)}d ago`
  }

  const base = $derived(syncLabel(status.data, failed, hnoteSync.failure))
  const label = $derived(base === 'synced' && pushedAt ? `synced · ${ago(pushedAt, now)}` : base)
  const Icon = $derived(busy ? RefreshCw : failed ? CloudOff : Cloud)
</script>

{#if busy}<span class="knowledge-sync-bar is-indeterminate" role="presentation"><span></span></span>{/if}
<button type="button" class="knowledge-sync" aria-label={failed ? 'retry handwritten sync' : 'handwritten sync status'}
  title={label} disabled={busy} onclick={() => void hnoteSync.now()}>
  <Icon size={14} class={busy ? 'animate-spin' : ''} /><span role="status">{label}</span>
</button>
