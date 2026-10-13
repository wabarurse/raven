<script lang="ts">
  // Handwritten tab, in the same language as the Notes tab (the shared
  // explorer's rows, header row and footer): the device's notebooks, newest
  // first, + New, long-press or swipe a row to delete. Sync is automatic; the
  // footer says where it stands, pull down or tap to run it now.
  import HnoteList from '@ui/features/hnotes/HnoteList.svelte'
  import HnoteSyncPill from '../components/HnoteSyncPill.svelte'
  import { confirmDestructive } from '../lib/actionSheet.svelte'
  import { impact, notify } from '../lib/haptics'
  import { installRowLongPress } from '../lib/longPress'
  import { nav } from '../lib/nav.svelte'
  import { pullToRefresh } from '../lib/pullToRefresh'
  import { keepScroll } from '../lib/scrollMemory'
  import { createHnote, deleteHnote, updateHnote, hnoteSync } from '../hnotes/data.svelte'
  import type { Hnote } from '../hnotes/types'

  const SCROLLER = '.knowledge-file-scroll'
  $effect(() => installRowLongPress())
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
    notify('warning')
    if (await confirmDestructive('Delete Notebook', 'Delete this handwritten note? This cannot be undone.', 'Delete')) deleteHnote.mutate(hnote.id)
  }
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark"
  use:keepScroll={{ key: 'hnotes', scroller: SCROLLER }}
  use:pullToRefresh={{ scroller: SCROLLER, onpull: (p) => (pull = p), onrefresh: refresh }}>
  <div class="mobile-refresh" class:is-active={refreshing} style="--pull: {pull}" aria-hidden={!refreshing && pull === 0}>
    <span class="mobile-spinner" class:is-static={!refreshing}></span>
  </div>
  <HnoteList layout="full" oncreate={create} creating={createHnote.pending}
    onselect={(id) => { impact('light'); nav.push({ kind: 'hnote', id }) }}
    onbookmark={(hnote) => updateHnote.mutate(hnote.id, { is_pinned: !hnote.isPinned })}
    ondelete={(hnote) => void actions(hnote)}>
    {#snippet footer()}<HnoteSyncPill />{/snippet}
  </HnoteList>
</div>
