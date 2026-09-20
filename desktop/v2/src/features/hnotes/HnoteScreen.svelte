<script lang="ts">
  // Handwritten notes, view-only (the iPad is the single writer), in the same
  // workspace as Notes: a list pane like the file explorer (⌘/Ctrl-J hides
  // it), a tab bar, the page previews, a status bar.
  import { Link2, PanelLeftClose, PanelLeftOpen, PenLine } from '@lucide/svelte'
  import LinkPicker from '../../components/LinkPicker.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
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
  let width = $state(Math.max(220, Math.min(480, Number(readString('twozero.hnotes.width')) || 280)))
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
  const title = $derived(hnote.data?.title ?? (hnotes.data ?? []).find((h) => h.id === selectedId)?.title ?? 'Untitled')
</script>

<div class="knowledge-workspace knowledge-theme-dark">
  {#if listOpen}
    <aside class="knowledge-files" aria-label="Handwritten notes" style="width: {width}px">
      <PaneResizeHandle label="Resize list" value={width} onchange={(next) => { width = next; writeString('twozero.hnotes.width', String(next)) }} />
      <div class="knowledge-file-tabs" data-tauri-drag-region>
        <span class="knowledge-pane-title" data-tauri-drag-region>Handwritten</span>
        <button type="button" class="knowledge-icon knowledge-collapse" aria-label="Toggle list" title="Hide list (⌘J)" onclick={toggleList}><PanelLeftClose size={17} /></button>
      </div>
      <div class="knowledge-file-scroll">
        {#if hnotes.isError}
          <p class="knowledge-empty-list" role="alert">{errorMessage(hnotes.error, 'Could not load handwritten notes.')}</p>
          <button type="button" class="knowledge-button" onclick={() => hnotes.refetch()}>Try again</button>
        {:else if hnotes.isSuccess && hnotes.data?.length === 0}
          <p class="knowledge-empty-list">No handwritten notes yet. Create one on your iPad.</p>
        {/if}
        {#each hnotes.data ?? [] as item (item.id)}
          <div class="knowledge-file-row {selectedId === item.id ? 'is-selected' : ''}" style="padding-left: 12px">
            <button type="button" class="knowledge-file-name" aria-current={selectedId === item.id ? 'true' : undefined} onclick={() => app.setSelected('hnotes', item.id)}>
              <PenLine size={13} /><span>{item.title ?? 'Untitled'}</span>
            </button>
            <span class="knowledge-file-meta">{formatDate(item.updatedAt)}</span>
          </div>
        {/each}
      </div>
      <div class="knowledge-vault"><span>twozerov2</span><SyncStatus compact /></div>
    </aside>
  {/if}
  <div class="knowledge-main">
    <div class="knowledge-tab-bar" data-tauri-drag-region>
      {#if !listOpen}<button type="button" class="knowledge-icon knowledge-reopen" aria-label="Toggle list" title="Show list (⌘J)" onclick={toggleList}><PanelLeftOpen size={17} /></button>{/if}
      {#if selectedId}
        <div class="knowledge-tabs" role="tablist" aria-label="Open handwritten notes">
          <div class="knowledge-tab is-active"><button type="button" role="tab" aria-selected="true"><PenLine size={13} /><span>{title}</span></button></div>
        </div>
      {/if}
      <div class="knowledge-tab-space" data-tauri-drag-region></div>
    </div>
    {#if selectedId}
      <div class="knowledge-note-navigation">
        <span class="knowledge-breadcrumb" data-testid="hnote-title">{title}</span>
        <button type="button" class="knowledge-icon" aria-label="Link..." title="Link to a note" onclick={() => (linking = true)}><Link2 size={16} /></button>
      </div>
      <div class="knowledge-hnote-pages" data-testid="hnote-pages">
        {#if pages.isError}
          <p class="knowledge-empty-list" role="alert">{errorMessage(pages.error, 'Could not load pages.')}</p>
        {:else if pages.isSuccess && sortedPages.length === 0}
          <div class="knowledge-empty">
            <PenLine size={40} strokeWidth={1} />
            <h2>No drawing yet</h2>
            <p>Open this note on your iPad to add a drawing.</p>
          </div>
        {/if}
        {#each sortedPages as page (page.id)}
          {#if page.previewUrl}
            <img src={page.previewUrl} alt={`Page ${page.position + 1}`} />
          {:else}
            <div class="knowledge-hnote-placeholder">Page {page.position + 1} — no preview yet</div>
          {/if}
        {/each}
      </div>
    {:else}
      <div class="knowledge-empty">
        <PenLine size={40} strokeWidth={1} />
        <h2>Select a handwritten note</h2>
        <p>Handwritten notes are written on your iPad and shown here.</p>
      </div>
    {/if}
    <footer class="knowledge-status">
      {#if selectedId && pages.isSuccess}<span>{sortedPages.length} {sortedPages.length === 1 ? 'page' : 'pages'}</span>{/if}
      {#if hnotes.data}<span>{hnotes.data.length} handwritten {hnotes.data.length === 1 ? 'note' : 'notes'}</span>{/if}
    </footer>
  </div>
</div>

{#if linking && selectedId}
  <LinkPicker entityType="hnote" entityId={selectedId} onclose={() => (linking = false)} />
{/if}
