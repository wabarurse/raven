<script lang="ts">
  // A floating "Retry sync" pill, only when a sync failed, on screens without
  // a list footer (a note, an attachment, a notebook) — under their header.
  // Tapping retries. The list screens show the same state in their footer.
  import { getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'

  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => (status = getSyncStatus())))
</script>

{#if status === 'error'}
  <button type="button" class="mobile-sync-pill" aria-label="Sync now" onclick={() => void syncNow()}>Saved locally · Retry sync</button>
{/if}
