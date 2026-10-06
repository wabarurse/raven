<script lang="ts">
  // The note explorer: a flat list of notes, full-text search, bookmarks and
  // trash, plus the attachment catalog. Port of v1's
  // features/notes/NotesList.tsx. `layout="full"` is the phone screen (mobile's
  // Notes tab): full width, one row of tabs + "new note" + a "⋯" menu (sort,
  // Trash), and no resize handle.
  import { ArrowDownAZ, ArrowLeft, Bookmark, ChevronRight, FilePlus2, Files, PanelLeftClose, RotateCcw, Search, Trash2, X } from '@lucide/svelte'
  import { groupByDate, plural } from '@notes-engine/dateGroups'
  import { buildNoteIndex, searchNotes } from '@notes-engine/knowledge'
  import AttachmentCatalog from '../../components/AttachmentCatalog.svelte'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import Menu from '../../components/ui/Menu.svelte'
  import MenuItem from '../../components/ui/MenuItem.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import RowActions from '../../components/ui/RowActions.svelte'
  import { createNote, deleteNote, hardDeleteNote, restoreNote, updateNote, useNotes, useTrashedNotes } from '../../lib/data.svelte'
  import { readString, writeString } from '../../lib/storage'

  let {
    selectedNoteId,
    onselect,
    oncreate,
    oncollapse,
    layout = 'pane',
    vaultName = 'twozerov2',
  }: {
    selectedNoteId?: string
    onselect: (id: string, offset?: number) => void
    /** A note the user just created — it opens ready to type, not to read. */
    oncreate?: (id: string) => void
    oncollapse?: () => void
    layout?: 'pane' | 'full'
    vaultName?: string
  } = $props()

  type Section = 'files' | 'search' | 'bookmarks' | 'trash'
  const SORTS = [['title', 'File name (A to Z)'], ['updated', 'Modified time (new to old)'], ['created', 'Created time (new to old)']] as const

  let section = $state<Section>('files')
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
  const visible = $derived(
    searchNotes(index, section === 'search' ? query : '')
      .filter((r) => section !== 'bookmarks' || byId.get(r.note.id)?.isBookmarked)
      .sort((a, b) => {
        if (section === 'search' && query) return b.score - a.score
        const first = byId.get(a.note.id)!, second = byId.get(b.note.id)!
        return Number(second.isBookmarked) - Number(first.isBookmarked)
          || (sort === 'title' ? first.title.localeCompare(second.title) : sort === 'updated' ? second.updatedAt.localeCompare(first.updatedAt) : second.createdAt.localeCompare(first.createdAt))
      }),
  )
  type Result = (typeof visible)[number]
  const loaded = $derived(section === 'trash' ? trashed.isSuccess : notes.isSuccess)
  // WAB-252: sorted by a time, the sidebar folds the list under date groups
  // (today, yesterday, this week, …). The phone list already dates every row,
  // so it stays flat.
  const grouped = $derived(layout === 'pane' && section === 'files' && sort !== 'title')
  const groups = $derived(grouped ? groupByDate(visible, (r) => (sort === 'created' ? byId.get(r.note.id)!.createdAt : byId.get(r.note.id)!.updatedAt)) : [])

  function newNote() {
    createNote.run({}).then((note) => (oncreate ?? onselect)(note.id), () => (error = 'Could not create note.'))
  }

  function toggleGroup(key: string) {
    const next = new Set(collapsed)
    if (next.has(key)) next.delete(key)
    else next.add(key)
    collapsed = next
  }

  const TABS = [['files', Files, 'Files'], ['search', Search, 'Search notes'], ['bookmarks', Bookmark, 'Bookmarks']] as const
  const shortDate = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })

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
  let searchInput: HTMLInputElement | undefined = $state()
  $effect(() => { searchInput?.focus() })
</script>

{#snippet row(result: Result)}
  {@const note = byId.get(result.note.id)!}
  <div class="knowledge-file-row {selectedNoteId === note.id ? 'is-selected' : ''}" style="padding-left: 12px">
    <button type="button" class="knowledge-file-name" title={note.title} onclick={() => section !== 'trash' && onselect(note.id, section === 'search' ? result.offset : undefined)}>
      {#if note.isBookmarked}<Bookmark size={11} fill="currentColor" />{/if}<span>{note.title}</span>
      {#if section === 'search' && query}<small>{#each highlight(result.excerpt, query) as part, i (i)}{#if part.match}<mark>{part.text}</mark>{:else}{part.text}{/if}{/each}</small>{/if}
    </button>
    {#if layout === 'full' && section !== 'trash'}<span class="knowledge-file-meta">{shortDate(note.updatedAt)}</span>{/if}
    {#if section === 'trash'}
      <button type="button" aria-label={'Restore ' + note.title} class="knowledge-icon" onclick={() => restoreNote.mutate(note.id)}><RotateCcw size={14} /></button>
      <button type="button" aria-label={'Delete forever ' + note.title} class="knowledge-icon" onclick={() => hardDeleteNote.mutate(note.id)}><Trash2 size={14} /></button>
    {:else}
      <RowActions name={note.title} actions={[
        { label: note.isBookmarked ? 'Remove bookmark' : 'Bookmark', icon: Bookmark, onselect: () => updateNote.mutate(note.id, { is_bookmarked: !note.isBookmarked }) },
        { label: 'Move to trash', icon: Trash2, destructive: true, separatorBefore: true, onselect: () => { if (note.id === selectedNoteId) onselect(''); deleteNote.mutate(note.id) } },
      ]} />
    {/if}
  </div>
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

<aside class="knowledge-files" class:is-full={layout === 'full'} aria-label="Note files" style={layout === 'full' ? undefined : `width: ${width}px`}>
  {#if layout === 'pane'}<PaneResizeHandle label="Resize file explorer" value={width} onchange={(next) => { width = next; writeString('twozero.notes.filesWidth', String(next)) }} />{/if}
  {#if layout === 'full'}
    <div class="knowledge-file-tabs">
      <span class="knowledge-pane-title mobile-pane-title">{section === 'trash' ? 'Trash' : section === 'bookmarks' ? 'Bookmarks' : section === 'search' ? 'Search' : 'Notes'}</span>
      {#if section === 'trash'}
        <button type="button" class="knowledge-icon" aria-label="Back to files" onclick={() => (section = 'files')}><ArrowLeft size={17} /></button>
      {:else}
        {#each TABS as [id, Icon, label] (id)}
          <button type="button" class="knowledge-icon" aria-label={label} title={label} aria-pressed={section === id} onclick={() => (section = id)}><Icon size={17} /></button>
        {/each}
      {/if}
      <span class="knowledge-tab-space"></span>
      {#if section === 'files'}
      <button type="button" class="knowledge-icon" aria-label={'Trash (' + (trashed.data?.length ?? 0) + ')'} title="Trash" onclick={() => (section = 'trash')}><Trash2 size={17} /></button>
      <button type="button" class="knowledge-icon" aria-label="+ New" title="New note" disabled={createNote.pending} onclick={newNote}><FilePlus2 size={17} /></button>
      <Menu label="Change sort order" class="knowledge-icon" contentClass="knowledge-sort-menu">
        {#snippet trigger()}<ArrowDownAZ size={17} />{/snippet}
        {#each SORTS as [value, label] (value)}
          <MenuItem onselect={() => { sort = value; writeString('twozero.notes.sort', value) }}>{sort === value ? '✓ ' : ''}{label}</MenuItem>
        {/each}
      </Menu>
      {/if}
    </div>
  {:else}
  <div class="knowledge-file-tabs" data-tauri-drag-region>
    {#each TABS as [id, Icon, label] (id)}
      <button type="button" class="knowledge-icon" aria-label={label} title={label} aria-pressed={section === id} onclick={() => (section = id)}><Icon size={17} /></button>
    {/each}
    {#if oncollapse}<button type="button" class="knowledge-icon knowledge-collapse" aria-label="Collapse file explorer" title="Collapse file explorer" onclick={oncollapse}><PanelLeftClose size={17} /></button>{/if}
  </div>
  <div class="knowledge-file-actions">
    {#if section === 'trash'}
      <button type="button" class="knowledge-icon" aria-label="Back to files" onclick={() => (section = 'files')}><ArrowLeft size={16} /></button>
    {:else}
      <button type="button" class="knowledge-icon" aria-label="+ New" title="New note" disabled={createNote.pending} onclick={newNote}><FilePlus2 size={17} /></button>
    {/if}
    <Menu label="Change sort order" class="knowledge-icon">
      {#snippet trigger()}<ArrowDownAZ size={17} />{/snippet}
      {#each SORTS as [value, label] (value)}
        <MenuItem onselect={() => { sort = value; writeString('twozero.notes.sort', value) }}>{sort === value ? '✓ ' : ''}{label}</MenuItem>
      {/each}
    </Menu>
  </div>
  {/if}
  {#if section === 'search'}
    <div class="knowledge-search">
      <Search size={15} />
      <input bind:this={searchInput} aria-label="Search notes" placeholder="Search notes" bind:value={query}
        type="search" autocorrect="off" autocapitalize="none" autocomplete="off" spellcheck="false" enterkeyhint="search" />
      {#if query}<button type="button" class="knowledge-search-clear" aria-label="Clear search" onclick={() => { query = ''; searchInput?.focus() }}><X size={14} /></button>{/if}
    </div>
  {/if}
  {#if section === 'bookmarks' || section === 'trash'}<div class="knowledge-section-label">{section === 'trash' ? 'Trash' : 'Bookmarks'}</div>{/if}
  <div class="knowledge-file-scroll">
    {#if grouped}{@render dateGroups()}{:else}{#each visible as result (result.note.id)}{@render row(result)}{/each}{/if}
    {#if loaded && !visible.length}<p class="knowledge-empty-list">{section === 'search' ? (query ? 'No notes match that search.' : 'Type to search your notes.') : section === 'bookmarks' ? 'Bookmark a note to see it here.' : section === 'trash' ? 'Nothing in Trash.' : 'No notes yet. Tap + to write one.'}</p>{/if}
    {#if section === 'files' || section === 'search'}<AttachmentCatalog query={section === 'search' ? query : ''} />{/if}
  </div>
  <div class="knowledge-vault"><span>{vaultName}</span><SyncStatus compact />{#if layout === 'pane'}<button type="button" class="knowledge-icon" title={'Trash (' + (trashed.data?.length ?? 0) + ')'} aria-label="Trash" onclick={() => (section = 'trash')}><Trash2 size={15} /></button>{/if}</div>
  {#if error}<p role="alert">{error}</p>{/if}
</aside>
