<script lang="ts">
  // One handwritten note in the workspace pane (view-only; the iPad is the
  // single writer): title row with "Link…", the page previews in position
  // order, a status bar.
  import { Link2, PenLine } from '@lucide/svelte'
  import PagePreview from './PagePreview.svelte'
  import LinkPicker from '../../components/LinkPicker.svelte'
  import { useHnotePages, useHnote, useHnotes } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'

  let { id }: { id: string } = $props()

  const hnotes = useHnotes()
  const hnote = useHnote(() => id)
  const pages = useHnotePages(() => id)
  const sortedPages = $derived([...(pages.data ?? [])].sort((a, b) => a.position - b.position))
  const title = $derived(hnote.data?.title ?? (hnotes.data ?? []).find((h) => h.id === id)?.title ?? 'Untitled')
  let linking = $state(false)
</script>

<div class="knowledge-note-pane">
  <div class="knowledge-note-navigation">
    <span class="knowledge-breadcrumb" data-testid="hnote-title">{title}</span>
    <button type="button" class="knowledge-icon" aria-label="Link..." title="Link to a note" onclick={() => (linking = true)}><Link2 size={16} /></button>
  </div>
  <div class="knowledge-hnote-pages" data-testid="hnote-pages">
    {#if pages.isError}
      <p class="knowledge-empty-list" role="alert">{errorMessage(pages.error, 'Could not load pages.')}</p>
      <button type="button" class="knowledge-button" onclick={() => pages.refetch()}>Try again</button>
    {:else if pages.isLoading}<p class="knowledge-empty-list" role="status">Loading pages…</p>
    {:else if pages.isSuccess && sortedPages.length === 0}
      <div class="knowledge-empty">
        <PenLine size={40} strokeWidth={1} />
        <h2>No drawing yet</h2>
        <p>Open this note on your iPad to add a drawing.</p>
      </div>
    {/if}
    {#each sortedPages as page (page.id)}
      {#key page.previewUrl ?? page.backgroundUrl}
        <PagePreview url={page.previewUrl ?? page.backgroundUrl} number={page.position + 1} />
      {/key}
    {/each}
  </div>
  <footer class="knowledge-status">
    {#if pages.isSuccess}<span>{sortedPages.length} {sortedPages.length === 1 ? 'page' : 'pages'}</span>{/if}
    {#if hnotes.data}<span>{hnotes.data.length} handwritten {hnotes.data.length === 1 ? 'note' : 'notes'}</span>{/if}
  </footer>
</div>

{#if linking}
  <LinkPicker entityType="hnote" entityId={id} onclose={() => (linking = false)} />
{/if}
