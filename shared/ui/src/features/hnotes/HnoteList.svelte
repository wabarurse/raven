<script lang="ts">
  import type { Snippet } from 'svelte'
  import { Bookmark, ChevronRight, Trash2 } from '@lucide/svelte'
  import { groupByDate, plural } from '@notes-engine/dateGroups'
  import LibraryHeader from '../../components/LibraryHeader.svelte'
  import LibraryRow from '../../components/LibraryRow.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import { bookmarkHnote, useHnotes, type Hnote } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'
  import { readString, writeString } from '../../lib/storage'

  let { selectedId, onselect, layout = 'pane', oncreate, creating = false, ondelete,
    onbookmark = (item) => bookmarkHnote.mutate(item.id, !item.isPinned), footer }: {
    selectedId?: string; onselect: (id: string) => void; layout?: 'pane' | 'full'; oncreate?: () => void; creating?: boolean
    ondelete?: (item: Hnote) => void; onbookmark?: (item: Hnote) => void; footer?: Snippet
  } = $props()
  const hnotes = useHnotes()
  let section = $state('files')
  let query = $state('')
  let sort = $state(readString('twozero.hnotes.sort') ?? 'updated')
  let width = $state(Math.max(220, Math.min(480, Number(readString('twozero.hnotes.width')) || 280)))
  let collapsed = $state(new Set<string>())
  const visible = $derived((hnotes.data ?? []).filter((h) =>
    (section !== 'bookmarks' || h.isPinned) && (section !== 'search' || (h.title ?? 'Untitled').toLocaleLowerCase().includes(query.trim().toLocaleLowerCase())))
    .sort((a, b) => Number(b.isPinned) - Number(a.isPinned) || (sort === 'title' ? (a.title ?? '').localeCompare(b.title ?? '') : (sort === 'created' ? b.createdAt.localeCompare(a.createdAt) : b.updatedAt.localeCompare(a.updatedAt)))))
  const grouped = $derived(layout === 'pane' && section === 'files' && sort !== 'title')
  const groups = $derived(groupByDate(visible, (h) => sort === 'created' ? h.createdAt : h.updatedAt))
</script>

{#snippet row(item: Hnote)}
  <LibraryRow title={item.title ?? 'Untitled'} selected={selectedId === item.id} bookmarked={item.isPinned}
    date={layout === 'full' ? item.updatedAt : undefined} onselect={() => onselect(item.id)}
    actions={[
      { label: item.isPinned ? 'Remove bookmark' : 'Bookmark', icon: Bookmark, onselect: () => onbookmark(item) },
      ...(ondelete ? [{ label: 'Delete', icon: Trash2, destructive: true, separatorBefore: true, onselect: () => ondelete?.(item) }] : []),
    ]} />
{/snippet}

<aside class="knowledge-files" class:is-full={layout === 'full'} aria-label="Handwritten notes" style={layout === 'pane' ? `width: ${width}px` : undefined}>
  {#if layout === 'pane'}<PaneResizeHandle label="Resize list" value={width} onchange={(next) => { width = next; writeString('twozero.hnotes.width', String(next)) }} />{/if}
  <LibraryHeader label="Handwritten" searchLabel="Search handwritten notes" {layout} bind:section bind:query bind:sort
    {oncreate} {creating} desktopSearch onsort={(value) => writeString('twozero.hnotes.sort', value)} />
  <div class="knowledge-file-scroll">
    {#if hnotes.isError}
      <p class="knowledge-empty-list" role="alert">{errorMessage(hnotes.error, 'Could not load handwritten notes.')}</p>
      <button type="button" class="knowledge-button" onclick={() => hnotes.refetch()}>Try again</button>
    {:else if hnotes.isLoading}<p class="knowledge-empty-list" role="status">Loading handwritten notes…</p>
    {:else if !visible.length}
      <p class="knowledge-empty-list">{section === 'bookmarks' ? 'Bookmark a handwritten note to see it here.' : section === 'search' ? 'No handwritten notes match that search.' : oncreate ? 'No handwritten notes yet. Tap + to start one.' : 'No handwritten notes yet. Create one on your iPad.'}</p>
    {/if}
    {#if grouped}
      {#each groups as group (group.key)}
        <section class="knowledge-date-group" aria-label={group.label}>
          <button type="button" class="knowledge-date-fold" aria-expanded={!collapsed.has(group.key)} onclick={() => { const next = new Set(collapsed); if (!next.delete(group.key)) next.add(group.key); collapsed = next }}>
            <ChevronRight size={12} aria-hidden="true" /><span>{group.label}</span><span class="knowledge-date-count">{plural(group.items.length, 'note')}</span>
          </button>
          {#if !collapsed.has(group.key)}{#each group.items as item (item.id)}{@render row(item)}{/each}{/if}
        </section>
      {/each}
    {:else}{#each visible as item (item.id)}{@render row(item)}{/each}{/if}
  </div>
  <div class="knowledge-vault"><span>{layout === 'full' ? 'TwoZero' : 'twozerov2'}</span>{#if footer}{@render footer()}{:else}<SyncStatus compact />{/if}</div>
</aside>
