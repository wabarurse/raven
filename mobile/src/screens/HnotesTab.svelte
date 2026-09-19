<script lang="ts">
  // Handwritten tab, in the same language as the Notes tab (the shared
  // explorer's rows, header row and footer): the device's notebooks, newest
  // first, + New, long-press to delete. Sync is automatic; the footer says
  // where it stands and retries on tap after a failure.
  import { FilePlus2 } from '@lucide/svelte'
  import { useHnotes } from '@ui/lib/data.svelte'
  import { actionSheet, confirmDestructive } from '../lib/actionSheet.svelte'
  import { longPress } from '../lib/longPress'
  import { nav } from '../lib/nav.svelte'
  import { createHnote, deleteHnote, hnoteSync, syncLabel, useSyncStatus } from '../hnotes/data.svelte'
  import type { Hnote } from '../hnotes/types'

  const hnotes = useHnotes()
  const status = useSyncStatus()
  const label = $derived(syncLabel(status.data, hnoteSync.failed))
  const formatDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })

  function create() {
    createHnote.run().then((hnote) => nav.push({ kind: 'hnote', id: hnote.id }), () => {})
  }

  async function actions(hnote: Hnote) {
    const title = hnote.title ?? 'Untitled'
    if ((await actionSheet.choose(title, [{ text: 'Delete', destructive: true }])) !== 0) return
    if (await confirmDestructive('Delete Notebook', 'Delete this handwritten note? This cannot be undone.', 'Delete')) deleteHnote.mutate(hnote.id)
  }
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark">
  <aside class="knowledge-files is-full" aria-label="Handwritten notes">
    <div class="knowledge-file-tabs">
      <span class="knowledge-pane-title mobile-pane-title">Handwritten</span>
      <button type="button" class="knowledge-icon" aria-label="+ New" title="New handwritten note" disabled={createHnote.pending} onclick={create}><FilePlus2 size={17} /></button>
    </div>
    <div class="knowledge-file-scroll">
      {#if hnotes.isSuccess && !(hnotes.data ?? []).length}
        <p class="knowledge-empty-list">No handwritten notes yet. Tap + to create one.</p>
      {/if}
      {#each hnotes.data ?? [] as hnote (hnote.id)}
        <div class="knowledge-file-row" style="padding-left: 12px" use:longPress={() => void actions(hnote)}>
          <button type="button" class="knowledge-file-name" aria-label={hnote.title ?? 'Untitled'} onclick={() => nav.push({ kind: 'hnote', id: hnote.id })}>
            <span>{hnote.title ?? 'Untitled'}</span>
          </button>
          <span class="knowledge-file-meta">{formatDate(hnote.updatedAt)}</span>
        </div>
      {/each}
    </div>
    <div class="knowledge-vault">
      <span>TwoZero</span>
      <button type="button" class="knowledge-sync" aria-label={hnoteSync.failed ? 'Retry handwritten sync' : 'Handwritten sync status'} disabled={!hnoteSync.failed} onclick={() => void hnoteSync.now()}><span role="status">{label}</span></button>
    </div>
  </aside>
</div>
