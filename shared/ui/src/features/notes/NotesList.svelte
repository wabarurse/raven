<script lang="ts">
  // The note explorer: a folder tree (titles with `/` are paths), full-text
  // search, bookmarks and trash, plus the attachment catalog. Port of v1's
  // features/notes/NotesList.tsx. `layout="full"` is the phone screen (mobile's
  // Notes tab): full width, one row of tabs + "new note" + a "⋯" menu (sort,
  // Trash), and no resize handle, folder or collapse-all controls.
  import { ArrowDownAZ, ArrowLeft, Bookmark, ChevronDown, ChevronRight, ChevronsUpDown, FilePlus2, Files, FolderPlus, PanelLeftClose, RotateCcw, Search, Trash2, X } from '@lucide/svelte'
  import { groupByDate, plural } from '@notes-engine/dateGroups'
  import { buildNoteIndex, searchNotes } from '@notes-engine/knowledge'
  import type { Note } from '@notes-engine/types'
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
  let moving = $state<Note | 'new-folder' | null>(null)
  let destination = $state('')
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
  // WAB-252: sorted by a time, the sidebar folds the tree under date groups
  // (today, yesterday, this week, …); a folder with notes in two groups shows
  // in both. The phone list already dates every row, so it stays flat.
  const grouped = $derived(layout === 'pane' && section === 'files' && sort !== 'title')
  const groups = $derived(grouped ? groupByDate(visible, (r) => (sort === 'created' ? byId.get(r.note.id)!.createdAt : byId.get(r.note.id)!.updatedAt)) : [])

  function newNote() {
    createNote.run({}).then((note) => (oncreate ?? onselect)(note.id), () => (error = 'Could not create note.'))
  }

  function toggleFolder(path: string) {
    const next = new Set(collapsed)
    if (next.has(path)) next.delete(path)
    else next.add(path)
    collapsed = next
  }

  function collapseAll() {
    collapsed = new Set(visible.flatMap((r) => { const parts = r.note.title.split('/'); return parts.slice(0, -1).map((_, i) => parts.slice(0, i + 1).join('/') + '/') }))
  }

  function folders(items: Result[], prefix: string): string[] {
    return [...new Set(items.filter((r) => r.note.title.startsWith(prefix)).flatMap((r) => { const tail = r.note.title.slice(prefix.length); return tail.includes('/') ? [tail.split('/')[0]] : [] }))].sort()
  }
  const leaves = (items: Result[], prefix: string) => items.filter((r) => r.note.title.startsWith(prefix) && !r.note.title.slice(prefix.length).includes('/'))

  async function saveFolder() {
    try {
      const folder = destination.trim().replace(/^\/+|\/+$/g, '')
      if (moving === 'new-folder') {
        if (!folder) return
        const note = await createNote.run({ title: folder + '/Untitled' })
        onselect(note.id)
      } else if (moving) {
        await updateNote.run(moving.id, { title: (folder ? folder + '/' : '') + moving.title.split('/').at(-1) })
      }
      moving = null
    } catch {
      error = 'Could not save the folder. Please retry.'
    }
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
  let folderInput: HTMLInputElement | undefined = $state()
  $effect(() => { searchInput?.focus() })
  $effect(() => { folderInput?.focus() })
</script>

{#snippet row(result: Result, depth: number)}
  {@const note = byId.get(result.note.id)!}
  <div class="knowledge-file-row {selectedNoteId === note.id ? 'is-selected' : ''}" style="padding-left: {12 + depth * 14}px">
    <button type="button" class="knowledge-file-name" title={note.title} onclick={() => section !== 'trash' && onselect(note.id, section === 'search' ? result.offset : undefined)}>
      {#if note.isBookmarked}<Bookmark size={11} fill="currentColor" />{/if}<span>{section === 'search' ? note.title : note.title.split('/').at(-1)}</span>
      {#if section === 'search' && query}<small>{#each highlight(result.excerpt, query) as part, i (i)}{#if part.match}<mark>{part.text}</mark>{:else}{part.text}{/if}{/each}</small>{/if}
    </button>
    {#if layout === 'full' && section !== 'trash'}<span class="knowledge-file-meta">{shortDate(note.updatedAt)}</span>{/if}
    {#if section === 'trash'}
      <button type="button" aria-label={'Restore ' + note.title} class="knowledge-icon" onclick={() => restoreNote.mutate(note.id)}><RotateCcw size={14} /></button>
      <button type="button" aria-label={'Delete forever ' + note.title} class="knowledge-icon" onclick={() => hardDeleteNote.mutate(note.id)}><Trash2 size={14} /></button>
    {:else}
      <RowActions name={note.title} actions={[
        { label: note.isBookmarked ? 'Remove bookmark' : 'Bookmark', icon: Bookmark, onselect: () => updateNote.mutate(note.id, { is_bookmarked: !note.isBookmarked }) },
        { label: 'Move to folder…', onselect: () => { moving = note; destination = note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '' } },
        { label: 'Move to trash', icon: Trash2, destructive: true, separatorBefore: true, onselect: () => { if (note.id === selectedNoteId) onselect(''); deleteNote.mutate(note.id) } },
      ]} />
    {/if}
  </div>
{/snippet}

{#snippet tree(items: Result[], prefix: string, depth: number)}
  {#each folders(items, prefix) as folder (prefix + folder)}
    {@const path = prefix + folder + '/'}
    <div>
      <button type="button" class="knowledge-folder" style="padding-left: {7 + depth * 14}px" aria-expanded={!collapsed.has(path)} onclick={() => toggleFolder(path)}>
        {#if collapsed.has(path)}<ChevronRight size={13} />{:else}<ChevronDown size={13} />{/if}{folder}
      </button>
      {#if !collapsed.has(path)}{@render tree(items, path, depth + 1)}{/if}
    </div>
  {/each}
  {#each leaves(items, prefix) as result (result.note.id)}{@render row(result, depth)}{/each}
{/snippet}

{#snippet dateGroups()}
  {#each groups as group (group.key)}
    {@const key = 'date:' + group.key}
    <section class="knowledge-date-group" aria-label={group.label}>
      <button type="button" class="knowledge-date-fold" aria-expanded={!collapsed.has(key)} onclick={() => toggleFolder(key)}>
        <ChevronRight size={12} aria-hidden="true" /><span>{group.label}</span><span class="knowledge-date-count">{plural(group.items.length, 'note')}</span>
      </button>
      {#if !collapsed.has(key)}{@render tree(group.items, '', 0)}{/if}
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
      <button type="button" class="knowledge-icon" aria-label="New folder" title="New folder" onclick={() => { moving = 'new-folder'; destination = '' }}><FolderPlus size={17} /></button>
    {/if}
    <Menu label="Change sort order" class="knowledge-icon">
      {#snippet trigger()}<ArrowDownAZ size={17} />{/snippet}
      {#each SORTS as [value, label] (value)}
        <MenuItem onselect={() => { sort = value; writeString('twozero.notes.sort', value) }}>{sort === value ? '✓ ' : ''}{label}</MenuItem>
      {/each}
    </Menu>
    <button type="button" class="knowledge-icon" title="Collapse all folders" aria-label="Collapse all folders" onclick={collapseAll}><ChevronsUpDown size={16} /></button>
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
    {#if grouped}{@render dateGroups()}{:else if section === 'files'}{@render tree(visible, '', 0)}{:else}{#each visible as result (result.note.id)}{@render row(result, 0)}{/each}{/if}
    {#if loaded && !visible.length}<p class="knowledge-empty-list">{section === 'search' ? (query ? 'No notes match that search.' : 'Type to search your notes.') : section === 'bookmarks' ? 'Bookmark a note to see it here.' : section === 'trash' ? 'Nothing in Trash.' : 'No notes yet. Tap + to write one.'}</p>{/if}
    {#if section === 'files' || section === 'search'}<AttachmentCatalog query={section === 'search' ? query : ''} />{/if}
  </div>
  <div class="knowledge-vault"><span>{vaultName}</span><SyncStatus compact />{#if layout === 'pane'}<button type="button" class="knowledge-icon" title={'Trash (' + (trashed.data?.length ?? 0) + ')'} aria-label="Trash" onclick={() => (section = 'trash')}><Trash2 size={15} /></button>{/if}</div>
  {#if error}<p role="alert">{error}</p>{/if}
  {#if moving}
    <div class="knowledge-dialog-backdrop" role="presentation" onmousedown={() => (moving = null)}>
      <div role="dialog" tabindex="-1" aria-label={moving === 'new-folder' ? 'New folder' : 'Move note'} class="knowledge-dialog" onmousedown={(e) => e.stopPropagation()}>
        <h2>{moving === 'new-folder' ? 'Create a note in a new folder' : 'Move note'}</h2>
        <input bind:this={folderInput} aria-label="Destination folder" placeholder="Projects/Ideas" bind:value={destination} onkeydown={(e) => { if (e.key === 'Enter') void saveFolder() }} />
        <div class="knowledge-dialog-actions"><button type="button" onclick={() => (moving = null)}>Cancel</button><button type="button" onclick={() => void saveFolder()}>{moving === 'new-folder' ? 'Create' : 'Move'}</button></div>
      </div>
    </div>
  {/if}
</aside>
