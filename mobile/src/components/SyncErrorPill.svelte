<script lang="ts">
  // A floating "Retry sync" pill, only when a sync failed, on screens without
  // a list footer (a note, an attachment, a notebook) — under their header.
  // Tapping retries. The list screens show the same state in their footer.
  import { getSyncError, getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'

  let status = $state(getSyncStatus())
  let errorKind = $state(getSyncError())
  $effect(() => subscribeSyncStatus(() => { status = getSyncStatus(); errorKind = getSyncError() }))
</script>

{#if status === 'error'}
  <button type="button" class="mobile-sync-pill" aria-label="sync now" onclick={() => void syncNow()}>{errorKind === 'token' ? 'api token rejected · check settings' : 'saved locally · retry sync'}</button>
{/if}
