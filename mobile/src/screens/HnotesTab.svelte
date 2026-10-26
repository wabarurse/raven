<script lang="ts">
  // Handwritten tab, in the same language as the Notes tab (the shared
  // explorer's rows, header row and footer): the device's notebooks, newest
  // first, + New, long-press or swipe a row to delete. Sync is automatic; the
  // footer says where it stands, pull down or tap to run it now.
  import { FilePlus2 } from '@lucide/svelte'
  import { useHnotes } from '@ui/lib/data.svelte'
  import HnoteSyncPill from '../components/HnoteSyncPill.svelte'
  import { actionSheet, confirmDestructive } from '../lib/actionSheet.svelte'
  import { impact, notify } from '../lib/haptics'
  import { longPress } from '../lib/longPress'
  import { nav } from '../lib/nav.svelte'
  import { pullToRefresh } from '../lib/pullToRefresh'
  import { keepScroll } from '../lib/scrollMemory'
  import { createHnote, deleteHnote, hnoteSync } from '../hnotes/data.svelte'
  import type { Hnote } from '../hnotes/types'

  const SCROLLER = '.knowledge-file-scroll'
  const hnotes = useHnotes()
  const formatDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
  let pull = $state(0)
  let refreshing = $state(false)

  function create() {
    impact('light')
    createHnote.run().then((hnote) => nav.push({ kind: 'hnote', id: hnote.id }), () => {})
  }

  function refresh() {
    if (refreshing) return
    refreshing = true
    impact('medium')
    void hnoteSync.now().then(() => notify('success')).finally(() => (refreshing = false))
  }

  async function actions(hnote: Hnote) {
    const title = hnote.title ?? 'untitled'
    if ((await actionSheet.choose(title, [{ text: 'delete', destructive: true }])) !== 0) return
    notify('warning')
    if (await confirmDestructive('delete notebook', 'delete this handwritten note? this cannot be undone.', 'delete')) deleteHnote.mutate(hnote.id)
  }
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark"
  use:keepScroll={{ key: 'hnotes', scroller: SCROLLER }}
  use:pullToRefresh={{ scroller: SCROLLER, onpull: (p) => (pull = p), onrefresh: refresh }}>
  <div class="mobile-refresh" class:is-active={refreshing} style="--pull: {pull}" aria-hidden={!refreshing && pull === 0}>
    <span class="mobile-spinner" class:is-static={!refreshing}></span>
  </div>
  <aside class="knowledge-files is-full" aria-label="handwritten notes">
    <div class="knowledge-file-tabs">
      <span class="knowledge-pane-title mobile-pane-title">handwritten</span>
      <span class="knowledge-tab-space"></span>
      <button type="button" class="knowledge-icon" aria-label="+ new" title="new handwritten note" disabled={createHnote.pending} onclick={create}><FilePlus2 size={17} /></button>
    </div>
    <div class="knowledge-file-scroll">
      {#if hnotes.isSuccess && !(hnotes.data ?? []).length}
        <p class="knowledge-empty-list">no handwritten notes yet. tap + to start one.</p>
      {/if}
      {#each hnotes.data ?? [] as hnote (hnote.id)}
        <div class="knowledge-file-row" style="padding-left: 12px" use:longPress={() => void actions(hnote)}>
          <button type="button" class="knowledge-file-name" aria-label={hnote.title ?? 'untitled'} onclick={() => { impact('light'); nav.push({ kind: 'hnote', id: hnote.id }) }}>
            <span>{hnote.title ?? 'untitled'}</span>
          </button>
          <span class="knowledge-file-meta">{formatDate(hnote.updatedAt)}</span>
        </div>
      {/each}
    </div>
    <div class="knowledge-vault"><span>raven</span><HnoteSyncPill /></div>
  </aside>
</div>
