<script lang="ts">
  // The note explorer: a flat list of notes, bookmarks and trash, plus the
  // attachment catalog.
  // The desktop pane (top-left-area pick, 2026-10-06): a 38px title strip that
  // only holds "new note" (the traffic lights and the sidebar toggle sit to its
  // left), then Notes / Bookmarks / Trash as text tabs with the sort menu — no
  // search tab (⌥Space / ⌘K spotlight is the search).
  // `layout="full"` is the phone screen (mobile's Notes tab): full width, one
  // row of icon tabs (files, search, bookmarks) + "new note" + sort, and no
  // resize handle.
  import { untrack } from 'svelte'
  import { Bookmark, ChevronRight, Globe, RotateCcw, Settings, Trash2 } from '@lucide/svelte'
  import { groupByDate, plural } from '@notes-engine/dateGroups'
  import { buildNoteIndex, searchNotes } from '@notes-engine/knowledge'
  import AttachmentCatalog from '../../components/AttachmentCatalog.svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import LibraryHeader from '../../components/LibraryHeader.svelte'
  import LibraryRow from '../../components/LibraryRow.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import { createNote, deleteNote, hardDeleteNote, restoreNote, updateNote, useNotes, useTrashedNotes } from '../../lib/data.svelte'
  import { readString, writeString } from '../../lib/storage'

  let {
    selectedNoteId,
    onselect,
    oncreate,
    layout = 'pane',
    vaultName = 'raven',
    hold = false,
    onsettings,
  }: {
    selectedNoteId?: string
    onselect: (id: string, offset?: number) => void
    /** A note the user just created — it opens ready to type, not to read. */
    oncreate?: (id: string) => void
    layout?: 'pane' | 'full'
    vaultName?: string
    /**
     * Keep the rows in their current order while true (the phone sets it while
     * a screen slides over or off the list): a save landing mid-move would
     * otherwise shuffle rows under the animation. Rows still update in place
     * and removed ones drop out; the re-sort happens when it clears.
     */
    hold?: boolean
    /** The phone has no settings screen: when given, the footer shows a gear that opens its settings sheet. */
    onsettings?: () => void
  } = $props()

  let section = $state('files')
  let query = $state('')
  // Modified (new to old): editing a note moves it to the top, which is the
  // order that reads as "most recent first" rather than random.
  let sort = $state(readString('twozero.notes.sort') ?? 'updated')
  let width = $state(Math.max(220, Math.min(480, Number(readString('twozero.notes.filesWidth')) || 280)))
  let collapsed = $state(new Set<string>())
  let error = $state('')

  const notes = useNotes()
  const trashed = useTrashedNotes()
  const source = $derived((section === 'trash' ? trashed.data : notes.data) ?? [])
  const byId = $derived(new Map(source.map((n) => [n.id, n])))
  const index = $derived(buildNoteIndex(source))
  const sorted = $derived(
    searchNotes(index, section === 'search' ? query : '')
      .filter((r) => section !== 'bookmarks' || byId.get(r.note.id)?.isBookmarked)
      .sort((a, b) => {
        if (section === 'search' && query) return b.score - a.score
        const first = byId.get(a.note.id)!, second = byId.get(b.note.id)!
        return Number(second.isBookmarked) - Number(first.isBookmarked)
          || (sort === 'title' ? first.title.localeCompare(second.title) : sort === 'updated' ? second.updatedAt.localeCompare(first.updatedAt) : second.createdAt.localeCompare(first.createdAt))
      }),
  )
  type Result = (typeof sorted)[number]
  // The order held while `hold` is on: ids in the order they were last shown.
  let heldOrder = $state<string[] | null>(null)
  $effect.pre(() => {
    if (!hold) heldOrder = null
    else if (!heldOrder) heldOrder = untrack(() => sorted.map((r) => r.note.id))
  })
  const visible = $derived.by(() => {
    if (!hold || !heldOrder) return sorted
    const current = new Map(sorted.map((r) => [r.note.id, r]))
    const kept = heldOrder.map((id) => current.get(id)).filter((r): r is Result => r !== undefined)
    const seen = new Set(heldOrder)
    return [...sorted.filter((r) => !seen.has(r.note.id)), ...kept]
  })
  const loaded = $derived(section === 'trash' ? trashed.isSuccess : notes.isSuccess)
  // WAB-252: sorted by a time, the sidebar folds the list under date groups
  // (today, yesterday, this week, …). The phone list already dates every row,
  // so it stays flat.
  const grouped = $derived(layout === 'pane' && section === 'files' && sort !== 'title')
  const groups = $derived(grouped ? groupByDate(visible, (r) => (sort === 'created' ? byId.get(r.note.id)!.createdAt : byId.get(r.note.id)!.updatedAt)) : [])

  function newNote() {
    createNote.run({}).then((note) => (oncreate ?? onselect)(note.id), () => (error = 'could not create note.'))
  }

  function toggleGroup(key: string) {
    const next = new Set(collapsed)
    if (next.has(key)) next.delete(key)
    else next.add(key)
    collapsed = next
  }

  /** Split a snippet around the search term so the match can be emphasised. */
  function highlight(text: string, term: string): { text: string; match: boolean }[] {
    const needle = term.trim().replace(/^"|"$/g, '')
    if (!needle) return [{ text, match: false }]
    const parts: { text: string; match: boolean }[] = []
    const haystack = text.toLocaleLowerCase(), wanted = needle.toLocaleLowerCase()
    let at = 0
    for (let found = haystack.indexOf(wanted); found >= 0; found = haystack.indexOf(wanted, at)) {
      if (found > at) parts.push({ text: text.slice(at, found), match: false })
      parts.push({ text: text.slice(found, found + needle.length), match: true })
      at = found + needle.length
    }
    if (at < text.length) parts.push({ text: text.slice(at), match: false })
    return parts
  }
</script>

{#snippet row(result: Result)}
  {@const note = byId.get(result.note.id)!}
  <LibraryRow title={note.title} selected={selectedNoteId === note.id} bookmarked={note.isBookmarked}
    date={layout === 'full' && section !== 'trash' ? note.updatedAt : undefined}
    onselect={() => section !== 'trash' && onselect(note.id, section === 'search' ? result.offset : undefined)}
    actions={section === 'trash' ? [] : [
      { label: note.isBookmarked ? 'remove bookmark' : 'bookmark', icon: Bookmark, onselect: () => updateNote.mutate(note.id, { is_bookmarked: !note.isBookmarked }) },
      { label: 'move to trash', icon: Trash2, destructive: true, separatorBefore: true, onselect: () => { if (note.id === selectedNoteId) onselect(''); deleteNote.mutate(note.id) } },
    ]}>
    {#if section === 'search' && query}<small>{#each highlight(result.excerpt, query) as part, i (i)}{#if part.match}<mark>{part.text}</mark>{:else}{part.text}{/if}{/each}</small>{/if}
    {#snippet trailing()}
      {#if note.isPublic}<span class="knowledge-file-public" role="img" aria-label="public" title="public"><Globe size={12} aria-hidden="true" /></span>{/if}
      {#if section === 'trash'}
        <button type="button" aria-label={'restore ' + note.title} class="knowledge-icon" onclick={() => restoreNote.mutate(note.id)}><RotateCcw size={14} /></button>
        <button type="button" aria-label={'delete forever ' + note.title} class="knowledge-icon" onclick={() => hardDeleteNote.mutate(note.id)}><Trash2 size={14} /></button>
      {/if}
    {/snippet}
  </LibraryRow>
{/snippet}

{#snippet dateGroups()}
  {#each groups as group (group.key)}
    {@const key = 'date:' + group.key}
    <section class="knowledge-date-group" aria-label={group.label}>
      <button type="button" class="knowledge-date-fold" aria-expanded={!collapsed.has(key)} onclick={() => toggleGroup(key)}>
        <ChevronRight size={12} aria-hidden="true" /><span>{group.label}</span><span class="knowledge-date-count">{plural(group.items.length, 'note')}</span>
      </button>
      {#if !collapsed.has(key)}{#each group.items as result (result.note.id)}{@render row(result)}{/each}{/if}
    </section>
  {/each}
{/snippet}

<aside class="knowledge-files" class:is-full={layout === 'full'} aria-label="note files" style={layout === 'full' ? undefined : `width: ${width}px`}>
  {#if layout === 'pane'}<PaneResizeHandle label="resize file explorer" value={width} onchange={(next) => { width = next; writeString('twozero.notes.filesWidth', String(next)) }} />{/if}
  <LibraryHeader label="notes" searchLabel="search notes" {layout} bind:section bind:query bind:sort
    oncreate={newNote} creating={createNote.pending} trashCount={trashed.data?.length ?? 0}
    onsort={(value) => writeString('twozero.notes.sort', value)} />
  <div class="knowledge-file-scroll">
    {#if grouped}{@render dateGroups()}{:else}{#each visible as result (result.note.id)}{@render row(result)}{/each}{/if}
    {#if loaded && !visible.length}<p class="knowledge-empty-list">{section === 'search' ? (query ? 'no notes match that search.' : 'type to search your notes.') : section === 'bookmarks' ? 'bookmark a note to see it here.' : section === 'trash' ? 'nothing in trash.' : 'no notes yet. tap + to write one.'}</p>{/if}
    {#if section === 'files' || section === 'search'}<AttachmentCatalog query={section === 'search' ? query : ''} />{/if}
  </div>
  <div class="knowledge-vault"><span>{vaultName}</span>{#if onsettings}<button type="button" class="knowledge-vault-settings" aria-label="settings" onclick={onsettings}><Settings size={15} /></button>{/if}<SyncStatus compact /></div>
  {#if error}<p role="alert">{error}</p>{/if}
</aside>
