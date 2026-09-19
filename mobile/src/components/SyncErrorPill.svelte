<script lang="ts">
  // The Expo app's floating SyncStatusPill: only visible when a sync failed,
  // pinned above the tab bar; tapping retries. (Lists show the inline shared
  // SyncStatus in their footer.)
  import { getSyncStatus, subscribeSyncStatus, syncNow } from '@notes-engine'

  let status = $state(getSyncStatus())
  $effect(() => subscribeSyncStatus(() => (status = getSyncStatus())))
</script>

{#if status === 'error'}
  <button type="button" class="mobile-sync-pill" aria-label="Sync now" onclick={() => void syncNow()}>Saved locally · Retry sync</button>
{/if}
