<script lang="ts">
  // Handwritten notes, view-only (the iPad is the single writer). v1's
  // FeatureShell: an offcanvas list (⌘/Ctrl-J) beside the desktop
  // HnoteEngine — title bar with "Link...", then the page previews.
  import { PanelLeft } from '@lucide/svelte'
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
  const trigger = 'inline-flex size-7 items-center justify-center rounded-md hover:bg-accent hover:text-accent-foreground [&_svg]:size-4'
</script>

<div class="relative flex h-full min-h-0 w-full overflow-hidden">
  <div class="bg-sidebar text-sidebar-foreground flex h-full shrink-0 flex-col overflow-hidden border-r transition-[width] duration-200 ease-linear" style="width: {listOpen ? 'var(--list-width)' : '0px'}">
    <div class="flex h-9 shrink-0 items-center border-b border-neutral-800 px-2">
      <button type="button" class={trigger} aria-label="Toggle list" title="Toggle list (⌘J)" onclick={toggleList}><PanelLeft /></button>
    </div>
    {#if listOpen}<section aria-label="Handwritten notes" class="flex h-full w-full flex-col" style="width: var(--list-width)">
      <div class="border-b border-neutral-800 px-3 py-3">
        <span class="text-xs font-semibold uppercase tracking-wider text-neutral-500">Handwritten Notes</span>
      </div>
      <div class="flex-1 overflow-y-auto">
        {#if hnotes.isError}
          <p class="px-4 py-6 text-center text-xs text-red-400" role="alert">{errorMessage(hnotes.error, 'Could not load handwritten notes.')}</p>
          <button type="button" class="mx-auto block text-xs text-neutral-400 hover:text-neutral-200" onclick={() => hnotes.refetch()}>Try again</button>
        {:else if hnotes.isSuccess && hnotes.data?.length === 0}
          <p class="px-4 py-6 text-center text-xs text-neutral-600">No handwritten notes yet. Create one on your iPad.</p>
        {/if}
        {#each hnotes.data ?? [] as item (item.id)}
          <button type="button" onclick={() => app.setSelected('hnotes', item.id)} aria-current={selectedId === item.id ? 'true' : undefined}
            class="group relative block w-full cursor-pointer border-b border-neutral-800/50 px-3 py-2.5 text-left transition-colors {selectedId === item.id ? 'bg-neutral-800' : 'hover:bg-neutral-900'}">
            <p class="truncate text-sm text-neutral-200">{item.title ?? 'Untitled'}</p>
            <p class="mt-0.5 text-xs text-neutral-600">{formatDate(item.updatedAt)}</p>
          </button>
        {/each}
      </div>
    </section>{/if}
  </div>
  <div class="bg-background relative flex min-w-0 flex-1 flex-col overflow-hidden">
    {#if !listOpen}
      <button type="button" class="{trigger} bg-background/80 absolute top-2 left-2 z-20 backdrop-blur" aria-label="Toggle list" title="Toggle list (⌘J)" onclick={toggleList}><PanelLeft /></button>
    {/if}
    <div class="flex-1 overflow-hidden">
      {#if selectedId}
        <div class="flex h-full w-full flex-col">
          <div class="flex shrink-0 items-center justify-between border-b border-neutral-800 px-4 py-2 {listOpen ? '' : 'pl-11'}">
            <p class="text-sm text-neutral-300" data-testid="hnote-title">{hnote.data?.title ?? 'Untitled'}</p>
            <div class="flex items-center gap-2">
              <button type="button" onclick={() => (linking = true)} class="rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 transition-colors hover:bg-neutral-700">Link...</button>
            </div>
          </div>
          <div class="flex flex-1 flex-col items-center gap-4 overflow-y-auto bg-neutral-950 p-6" data-testid="hnote-pages">
            {#if pages.isError}
              <p class="m-auto text-sm text-red-400" role="alert">{errorMessage(pages.error, 'Could not load pages.')}</p>
            {:else if pages.isSuccess && sortedPages.length === 0}
              <div class="m-auto flex flex-col items-center gap-3 text-center">
                <span class="text-4xl">✏️</span>
                <p class="text-sm text-neutral-500">No drawing yet</p>
                <p class="text-xs text-neutral-600">Open this note on your iPad to add a drawing.</p>
              </div>
            {/if}
            {#each sortedPages as page (page.id)}
              {#if page.previewUrl}
                <img src={page.previewUrl} alt={`Page ${page.position + 1}`} class="max-w-full rounded-lg object-contain shadow-lg" />
              {:else}
                <div class="flex aspect-[8.5/11] w-full max-w-2xl items-center justify-center rounded-lg border border-neutral-800 bg-neutral-900">
                  <p class="text-xs text-neutral-600">Page {page.position + 1} — no preview yet</p>
                </div>
              {/if}
            {/each}
          </div>
        </div>
      {:else}
        <div class="flex h-full items-center justify-center"><p class="text-sm text-neutral-600">Select a handwritten note</p></div>
      {/if}
    </div>
  </div>
</div>

{#if linking && selectedId}
  <LinkPicker entityType="hnote" entityId={selectedId} onclose={() => (linking = false)} />
{/if}
