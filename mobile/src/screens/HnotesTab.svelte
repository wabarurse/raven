<script lang="ts">
  // Handwritten tab (the Expo app's app/(tabs)/hnotes): the device's
  // notebooks, newest first, with Sync (pending count), + New and delete.
  import { useHnotes } from '@ui/lib/data.svelte'
  import { toast } from '@ui/lib/toast.svelte'
  import { confirmDestructive } from '../lib/actionSheet.svelte'
  import { nav } from '../lib/nav.svelte'
  import { createHnote, deleteHnote, syncHnotesNow, useSyncStatus } from '../hnotes/data.svelte'

  const hnotes = useHnotes()
  const status = useSyncStatus()
  const syncing = $derived(syncHnotesNow.pending || !!status.data?.syncing)
  const pending = $derived(status.data?.pendingChanges ?? 0)
  const formatDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })

  function create() {
    createHnote.run().then((hnote) => nav.push({ kind: 'hnote', id: hnote.id }), () => {})
  }

  async function sync() {
    try {
      const result = await syncHnotesNow.run()
      toast.success(result.pushed ? 'Synced to server' : 'Already up to date')
    } catch (err) {
      console.warn('Manual sync failed', err)
      toast.error('Sync failed — changes are safe on this device.')
    }
  }

  async function remove(id: string) {
    if (await confirmDestructive('Delete Notebook', 'Delete this handwritten note? This cannot be undone.', 'Delete')) deleteHnote.mutate(id)
  }
</script>

<div class="mobile-screen mobile-safe-top mobile-list-screen">
  <header class="mobile-list-header">
    <h1>Handwritten</h1>
    <button type="button" class="mobile-pill-button" aria-label={syncing ? 'Syncing handwritten notes' : 'Sync handwritten notes'} disabled={syncing} onclick={() => void sync()}>
      {#if syncing}<span class="mobile-spinner" aria-hidden="true"></span>{:else}{pending > 0 ? `Sync (${pending})` : 'Sync'}{/if}
    </button>
    <button type="button" class="mobile-pill-button is-primary" disabled={createHnote.pending} onclick={create}>+ New</button>
  </header>
  <p class="mobile-muted mobile-last-synced">{status.data?.lastPushAt ? `Last synced ${formatDate(status.data.lastPushAt)}` : 'Not synced yet'}</p>
  <div class="mobile-list" aria-label="Handwritten notes">
    {#if hnotes.isLoading}
      <p class="mobile-center"><span class="mobile-spinner" aria-hidden="true"></span></p>
    {:else if !(hnotes.data ?? []).length}
      <p class="mobile-empty">No handwritten notes yet. Tap "+ New" to create one.</p>
    {/if}
    {#each hnotes.data ?? [] as hnote (hnote.id)}
      <div class="mobile-list-row">
        <button type="button" class="mobile-list-row-main" onclick={() => nav.push({ kind: 'hnote', id: hnote.id })}>
          <span>{hnote.title ?? 'Untitled'}</span><small>{formatDate(hnote.updatedAt)}</small>
        </button>
        <button type="button" class="mobile-icon" aria-label={'Delete ' + (hnote.title ?? 'Untitled')} onclick={() => void remove(hnote.id)}>×</button>
      </div>
    {/each}
  </div>
</div>
