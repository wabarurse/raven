<script lang="ts">
  // Notes tab: the shared explorer (note list, search, bookmarks, sort,
  // Trash, attachments) at phone width. Long-press or swipe a row for its
  // actions; pull down to sync; the list comes back where you left it.
  import { syncNow } from '@notes-engine'
  import NotesList from '@ui/features/notes/NotesList.svelte'
  import SettingsSheet from '../components/SettingsSheet.svelte'
  import { impact, notify } from '../lib/haptics'
  import { installRowLongPress } from '../lib/longPress'
  import { nav } from '../lib/nav.svelte'
  import { pullToRefresh } from '../lib/pullToRefresh'
  import { keepScroll } from '../lib/scrollMemory'

  const SCROLLER = '.knowledge-file-scroll'
  let pull = $state(0)
  let refreshing = $state(false)
  let settings = $state(false)

  $effect(() => installRowLongPress())

  function refresh() {
    if (refreshing) return
    refreshing = true
    impact('medium')
    void syncNow().then(() => notify('success')).finally(() => (refreshing = false))
  }

  function open(id: string, offset?: number) {
    if (!id) return
    impact('light')
    nav.openNote(id, offset)
  }
</script>

<div class="mobile-screen mobile-safe-top knowledge-workspace knowledge-theme-dark"
  use:keepScroll={{ key: 'notes', scroller: SCROLLER }}
  use:pullToRefresh={{ scroller: SCROLLER, onpull: (p) => (pull = p), onrefresh: refresh }}>
  <div class="mobile-refresh" class:is-active={refreshing} style="--pull: {pull}" aria-hidden={!refreshing && pull === 0}>
    <span class="mobile-spinner" class:is-static={!refreshing}></span>
  </div>
  <!-- hold: nothing in the list reorders under a screen sliding over or off it. -->
  <NotesList
    layout="full"
    vaultName="raven"
    hold={nav.moving}
    onselect={open}
    oncreate={(id) => nav.openNote(id, undefined, { mode: 'live', focusBody: true })}
    onsettings={() => { impact('light'); settings = true }}
  />
</div>

{#if settings}<SettingsSheet onclose={() => (settings = false)} />{/if}
