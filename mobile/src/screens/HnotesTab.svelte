<script lang="ts">
  // Handwritten tab, in the same language as the Notes tab (the shared
  // explorer's rows, header row and footer): the device's notebooks, newest
  // first, + New (a small sheet: the one creation-only choice, "infinite
  // note"), long-press or swipe a row to delete. Sync is automatic; the
  // footer says where it stands, pull down or tap to run it now.
  import HnoteList from '@ui/features/hnotes/HnoteList.svelte'
  import { Settings } from '@lucide/svelte'
  import HnoteSyncPill from '../components/HnoteSyncPill.svelte'
  import SettingsSheet from '../components/SettingsSheet.svelte'
  import Sheet from '../components/Sheet.svelte'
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
  let creating = $state(false)
  let settings = $state(false)
  // The infinite toggle exists only on this sheet: a notebook's layout is set
  // once at creation (repo.createHnote) and no later screen can switch it.
  let infinite = $state(false)

  function openCreate() {
    impact('light')
    infinite = false
    creating = true
  }
  function create() {
    creating = false
    createHnote.run({ layout: infinite ? 'infinite' : 'pages' }).then((hnote) => nav.push({ kind: 'hnote', id: hnote.id }), () => {})
  }

  function refresh() {
    if (refreshing) return
    refreshing = true
    impact('medium')
    void hnoteSync.now().then(() => notify('success')).finally(() => (refreshing = false))
  }

  async function actions(hnote: Hnote) {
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
  <HnoteList layout="full" oncreate={openCreate} creating={createHnote.pending}
    onselect={(id) => { impact('light'); nav.push({ kind: 'hnote', id }) }}
    onbookmark={(hnote) => updateHnote.mutate(hnote.id, { is_pinned: !hnote.isPinned })}
    ondelete={(hnote) => void actions(hnote)}>
    {#snippet footer()}<button type="button" class="knowledge-vault-settings" aria-label="settings" onclick={() => { impact('light'); settings = true }}><Settings size={15} /></button><HnoteSyncPill />{/snippet}
  </HnoteList>
</div>

{#if settings}<SettingsSheet onclose={() => (settings = false)} />{/if}

{#if creating}
  <Sheet title="new handwritten note" onclose={() => (creating = false)}>
    <button type="button" class="mobile-row mobile-toggle-row" role="switch" aria-checked={infinite} onclick={() => { impact('light'); infinite = !infinite }}>
      <span class="mobile-toggle-text">infinite note<small>one canvas that grows as you write, instead of pages. this can't be changed later.</small></span>
      <span class="mobile-toggle" aria-hidden="true"></span>
    </button>
    <button type="button" class="mobile-row mobile-row-primary" onclick={create}>{infinite ? 'create infinite note' : 'create notebook'}</button>
  </Sheet>
{/if}
