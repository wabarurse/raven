<script lang="ts">
  // Handwritten notes: a view-only mirror of what the iPad pushes (it is the
  // single writer, so there are no write affordances here). A list pane that
  // ⌘J hides, and the selected note's pages. Port of v1's HnoteScreen +
  // HnotesList + the desktop HnoteEngine.
  import { PanelLeftClose, PanelLeftOpen } from '@lucide/svelte'
  import LinkPicker from '../../components/LinkPicker.svelte'
  import { app } from '../../lib/appState.svelte'
  import { useHnotePages, useHnote, useHnotes } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'
  import { readString, writeString } from '../../lib/storage'

  const hnotes = useHnotes()
  const selectedId = $derived(app.selectedByView.hnotes)
  const hnote = useHnote(() => selectedId ?? '')
  const pages = useHnotePages(() => selectedId ?? '')
  const sortedPages = $derived([...(pages.data ?? [])].sort((a, b) => a.position - b.position))
  let listOpen = $state(readString('twozero.hnotes.list') !== 'closed')
  let linking = $state(false)

  const formatDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })

  function toggleList() {
    listOpen = !listOpen
    writeString('twozero.hnotes.list', listOpen ? 'open' : 'closed')
  }

  $effect(() => {
    const onKey = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'j') { event.preventDefault(); toggleList() }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  })
</script>

<div class="split-screen">
  {#if listOpen}
    <section class="list-pane" aria-label="Handwritten notes">
      <div class="toolbar">
        <span>handwritten notes {#if hnotes.data}<span class="count">{hnotes.data.length}</span>{/if}</span>
        <button type="button" class="icon-button" aria-label="Toggle list" title="hide list (⌘J)" onclick={toggleList}><PanelLeftClose size={14} /></button>
      </div>
      <div class="list">
        {#if hnotes.isError}
          <p class="notice error" role="alert">{errorMessage(hnotes.error, 'Could not load handwritten notes.')}</p>
          <button type="button" class="text-button" onclick={() => hnotes.refetch()}>retry</button>
        {:else if hnotes.isSuccess && hnotes.data?.length === 0}
          <p class="empty-state">no handwritten notes yet. create one on your iPad.</p>
        {/if}
        {#each hnotes.data ?? [] as item (item.id)}
          <button type="button" class="row entity-row" class:selected={selectedId === item.id} aria-current={selectedId === item.id ? 'true' : undefined} onclick={() => app.setSelected('hnotes', item.id)}>
            <span class="row-title">{item.title ?? 'Untitled'}</span>
            <span class="row-id">{formatDate(item.updatedAt)}</span>
          </button>
        {/each}
      </div>
    </section>
  {/if}
  <section class="detail-pane">
    {#if selectedId}
      <div class="breadcrumb">
        {#if !listOpen}<button type="button" class="icon-button" aria-label="Toggle list" title="show list (⌘J)" onclick={toggleList}><PanelLeftOpen size={14} /></button>{/if}
        <span class="breadcrumb-current">{hnote.data?.title ?? 'Untitled'}</span>
        <button type="button" class="push-right" onclick={() => (linking = true)}>link…</button>
      </div>
      <div class="pages">
        {#if pages.isError}
          <p class="notice error" role="alert">{errorMessage(pages.error, 'Could not load pages.')}</p>
        {:else if pages.isSuccess && sortedPages.length === 0}
          <div class="empty-pane">
            <p>no drawing yet</p>
            <p class="muted">open this note on your iPad to add a drawing.</p>
          </div>
        {/if}
        {#each sortedPages as page (page.id)}
          {#if page.previewUrl}
            <img src={page.previewUrl} alt={`Page ${page.position + 1}`} class="page-image" />
          {:else}
            <div class="page-placeholder"><p class="muted">page {page.position + 1} — no preview yet</p></div>
          {/if}
        {/each}
      </div>
    {:else}
      <div class="empty-pane">
        {#if !listOpen}<button type="button" class="icon-button" aria-label="Toggle list" title="show list (⌘J)" onclick={toggleList}><PanelLeftOpen size={14} /></button>{/if}
        <p>select a handwritten note</p>
      </div>
    {/if}
  </section>
</div>

{#if linking && selectedId}
  <LinkPicker entityType="hnote" entityId={selectedId} onclose={() => (linking = false)} />
{/if}
