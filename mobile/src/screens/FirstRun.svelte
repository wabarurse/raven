<script lang="ts">
  // A cold start on a new phone has nothing local to show yet, and an empty
  // list reads as "you have no notes". Show the first pull instead, until it
  // lands or fails (after which the list — or SyncErrorPill — takes over).
  import { getSyncProgress, getSyncStatus, subscribeSyncStatus } from '@notes-engine'
  import { NotebookPen } from '@lucide/svelte'

  let progress = $state(getSyncProgress())
  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => { progress = getSyncProgress(); status = getSyncStatus() }))

  const ratio = $derived(progress && progress.total > 0 ? Math.min(1, progress.done / progress.total) : null)
  const detail = $derived(
    progress && progress.total > 0 ? `${progress.done} of ${progress.total}`
      : status === 'pulling' || status === 'pushing' ? 'fetching your notes…'
      : 'connecting…',
  )
</script>

<div class="mobile-screen mobile-safe-top mobile-first-run">
  <div class="mobile-first-run-mark" aria-hidden="true"><NotebookPen size={34} strokeWidth={1.6} /></div>
  <h1>setting up your notes…</h1>
  <p class="mobile-muted" role="status">{detail}</p>
  <div class="mobile-progress" class:is-indeterminate={ratio === null} role="progressbar"
    aria-valuemin={0} aria-valuemax={progress?.total ?? 100} aria-valuenow={progress?.done}>
    <span style={ratio === null ? undefined : `width: ${Math.round(ratio * 100)}%`}></span>
  </div>
</div>
