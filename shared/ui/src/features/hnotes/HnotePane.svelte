<script lang="ts">
  // One handwritten note in the workspace pane (view-only; the iPad is the
  // single writer): title row with "Link…", the page previews in position
  // order, a status bar.
  import { Link2, PenLine } from '@lucide/svelte'
  import LinkPicker from '../../components/LinkPicker.svelte'
  import { useHnotePages, useHnote, useHnotes } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'

  let { id }: { id: string } = $props()

  const hnotes = useHnotes()
  const hnote = useHnote(() => id)
  const pages = useHnotePages(() => id)
  const sortedPages = $derived([...(pages.data ?? [])].sort((a, b) => a.position - b.position))
  const title = $derived(hnote.data?.title ?? (hnotes.data ?? []).find((h) => h.id === id)?.title ?? 'untitled')
  // An infinite note is one tall canvas; its single preview renders at natural
  // height (the img rule caps width only), and the footer says what it is.
  const infinite = $derived((hnote.data ?? (hnotes.data ?? []).find((h) => h.id === id))?.layout === 'infinite')
  let linking = $state(false)
</script>

<div class="knowledge-note-pane">
  <div class="knowledge-note-navigation">
    <span class="knowledge-breadcrumb" data-testid="hnote-title">{title}</span>
    <button type="button" class="knowledge-icon" aria-label="link..." title="link to a note" onclick={() => (linking = true)}><Link2 size={16} /></button>
  </div>
  <div class="knowledge-hnote-pages" data-testid="hnote-pages">
    {#if pages.isError}
      <p class="knowledge-empty-list" role="alert">{errorMessage(pages.error, 'could not load pages.')}</p>
    {:else if pages.isSuccess && sortedPages.length === 0}
      <div class="knowledge-empty">
        <PenLine size={40} strokeWidth={1} />
        <h2>no drawing yet</h2>
        <p>open this note on your ipad to add a drawing.</p>
      </div>
    {/if}
    {#each sortedPages as page (page.id)}
      {#if page.previewUrl}
        <img src={page.previewUrl} alt={infinite ? 'infinite canvas' : `page ${page.position + 1}`} />
      {:else}
        <div class="knowledge-hnote-placeholder">{infinite ? 'infinite canvas' : `page ${page.position + 1}`} — no preview yet</div>
      {/if}
    {/each}
  </div>
  <footer class="knowledge-status">
    {#if pages.isSuccess}<span>{infinite ? 'infinite canvas' : `${sortedPages.length} ${sortedPages.length === 1 ? 'page' : 'pages'}`}</span>{/if}
    {#if hnotes.data}<span>{hnotes.data.length} handwritten {hnotes.data.length === 1 ? 'note' : 'notes'}</span>{/if}
  </footer>
</div>

{#if linking}
  <LinkPicker entityType="hnote" entityId={id} onclose={() => (linking = false)} />
{/if}
