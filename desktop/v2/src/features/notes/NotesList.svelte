<script lang="ts">
  // The note explorer: a folder tree (titles with `/` are paths), full-text
  // search, bookmarks and trash, plus the attachment catalog. Port of v1's
  // features/notes/NotesList.tsx.
  import { ArrowDownAZ, ArrowLeft, Bookmark, ChevronDown, ChevronRight, ChevronsDownUp, FilePlus2, Files, FolderPlus, PanelLeftClose, RotateCcw, Search, Trash2 } from '@lucide/svelte'
  import { buildNoteIndex, searchNotes } from '@notes-engine/knowledge'
  import type { Note } from '@notes-engine/types'
  import AttachmentCatalog from '../../components/AttachmentCatalog.svelte'
  import Dialog from '../../components/ui/Dialog.svelte'
  import Menu from '../../components/ui/Menu.svelte'
  import MenuItem from '../../components/ui/MenuItem.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import RowActions from '../../components/ui/RowActions.svelte'
  import { createNote, deleteNote, hardDeleteNote, restoreNote, updateNote, useNotes, useTrashedNotes } from '../../lib/data.svelte'
  import { readString, writeString } from '../../lib/storage'

  let { selectedNoteId, onselect, oncollapse }: { selectedNoteId?: string; onselect: (id: string, offset?: number) => void; oncollapse?: () => void } = $props()

  type Section = 'files' | 'search' | 'bookmarks' | 'trash'
  const SORTS = [['title', 'file name (a to z)'], ['updated', 'modified time (new to old)'], ['created', 'created time (new to old)']] as const

  let section = $state<Section>('files')
  let query = $state('')
  let sort = $state(readString('twozero.notes.sort') ?? 'title')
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

  function newNote() {
    createNote.run({}).then((note) => onselect(note.id), () => (error = 'Could not create note.'))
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

  function folders(prefix: string): string[] {
    return [...new Set(visible.filter((r) => r.note.title.startsWith(prefix)).flatMap((r) => { const tail = r.note.title.slice(prefix.length); return tail.includes('/') ? [tail.split('/')[0]] : [] }))].sort()
  }
  const leaves = (prefix: string) => visible.filter((r) => r.note.title.startsWith(prefix) && !r.note.title.slice(prefix.length).includes('/'))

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
</script>

{#snippet row(result: Result, depth: number)}
  {@const note = byId.get(result.note.id)!}
  <div class="explorer-row" class:selected={selectedNoteId === note.id} style="padding-left: {8 + depth * 14}px">
    <button type="button" class="explorer-name" title={note.title} onclick={() => section !== 'trash' && onselect(note.id, section === 'search' ? result.offset : undefined)}>
      {#if note.isBookmarked}<Bookmark size={11} fill="currentColor" aria-label="Bookmarked" />{/if}
      <span>{section === 'search' ? note.title : note.title.split('/').at(-1)}</span>
      {#if section === 'search' && query}<small>{result.excerpt}</small>{/if}
    </button>
    {#if section === 'trash'}
      <button type="button" class="icon-button" aria-label={'Restore ' + note.title} title="restore" onclick={() => restoreNote.mutate(note.id)}><RotateCcw size={13} /></button>
      <button type="button" class="icon-button" aria-label={'Delete forever ' + note.title} title="delete forever" onclick={() => hardDeleteNote.mutate(note.id)}><Trash2 size={13} /></button>
    {:else}
      <RowActions name={note.title} actions={[
        { label: note.isBookmarked ? 'remove bookmark' : 'bookmark', icon: Bookmark, onselect: () => updateNote.mutate(note.id, { is_bookmarked: !note.isBookmarked }) },
        { label: 'move to folder…', onselect: () => { moving = note; destination = note.title.includes('/') ? note.title.slice(0, note.title.lastIndexOf('/')) : '' } },
        { label: 'move to trash', icon: Trash2, danger: true, separatorBefore: true, onselect: () => { if (note.id === selectedNoteId) onselect(''); deleteNote.mutate(note.id) } },
      ]} />
    {/if}
  </div>
{/snippet}

{#snippet tree(prefix: string, depth: number)}
  {#each folders(prefix) as folder (prefix + folder)}
    {@const path = prefix + folder + '/'}
    <div>
      <button type="button" class="explorer-folder" style="padding-left: {4 + depth * 14}px" aria-expanded={!collapsed.has(path)} onclick={() => toggleFolder(path)}>
        {#if collapsed.has(path)}<ChevronRight size={12} />{:else}<ChevronDown size={12} />{/if}{folder}
      </button>
      {#if !collapsed.has(path)}{@render tree(path, depth + 1)}{/if}
    </div>
  {/each}
  {#each leaves(prefix) as result (result.note.id)}{@render row(result, depth)}{/each}
{/snippet}

<aside class="explorer" aria-label="Note files" style="width: {width}px">
  <PaneResizeHandle label="Resize file explorer" value={width} onchange={(next) => { width = next; writeString('twozero.notes.filesWidth', String(next)) }} />
  <div class="explorer-tabs">
    {#each TABS as [id, Icon, label] (id)}
      <button type="button" class="icon-button" aria-label={label} title={label.toLowerCase()} aria-pressed={section === id} onclick={() => (section = id)}><Icon size={14} /></button>
    {/each}
    {#if oncollapse}<button type="button" class="icon-button push-right" aria-label="Collapse file explorer" title="collapse file explorer" onclick={oncollapse}><PanelLeftClose size={14} /></button>{/if}
  </div>
  <div class="explorer-actions">
    {#if section === 'trash'}
      <button type="button" class="icon-button" aria-label="Back to files" title="back to files" onclick={() => (section = 'files')}><ArrowLeft size={14} /></button>
    {:else}
      <button type="button" class="icon-button" aria-label="+ New" title="new note" disabled={createNote.pending} onclick={newNote}><FilePlus2 size={14} /></button>
      <button type="button" class="icon-button" aria-label="New folder" title="new folder" onclick={() => { moving = 'new-folder'; destination = '' }}><FolderPlus size={14} /></button>
    {/if}
    <Menu label="Change sort order" title="sort by">
      {#snippet trigger()}<ArrowDownAZ size={14} />{/snippet}
      {#each SORTS as [value, label] (value)}
        <MenuItem checked={sort === value} onselect={() => { sort = value; writeString('twozero.notes.sort', value) }}>{label}</MenuItem>
      {/each}
    </Menu>
    <button type="button" class="icon-button" title="collapse all folders" aria-label="Collapse all folders" onclick={collapseAll}><ChevronsDownUp size={14} /></button>
  </div>
  {#if section === 'search'}
    <div class="search-row explorer-search">
      <Search size={12} />
      <!-- svelte-ignore a11y_autofocus -->
      <input autofocus aria-label="Search notes" placeholder="search…" bind:value={query} autocomplete="off" data-1p-ignore data-lpignore="true" />
    </div>
  {/if}
  {#if section === 'bookmarks' || section === 'trash'}
    <div class="list-heading">{section} <span class="count">{visible.length}</span></div>
  {/if}
  <div class="explorer-scroll">
    {#if section === 'files'}{@render tree('', 0)}{:else}{#each visible as result (result.note.id)}{@render row(result, 0)}{/each}{/if}
    {#if loaded && !visible.length}
      <p class="empty-state">{section === 'search' ? 'no matching notes' : section === 'bookmarks' ? 'bookmark a note to see it here.' : section === 'trash' ? 'trash is empty' : 'no notes yet'}</p>
    {/if}
    {#if section === 'files' || section === 'search'}<AttachmentCatalog query={section === 'search' ? query : ''} />{/if}
  </div>
  <div class="footer-bar explorer-footer">
    <span>twozero</span>
    <button type="button" class="text-button push-right" title={'trash (' + (trashed.data?.length ?? 0) + ')'} aria-label="Trash" onclick={() => (section = 'trash')}><Trash2 size={12} />{#if trashed.data?.length}<span>{trashed.data.length}</span>{/if}</button>
  </div>
  {#if error}<p class="notice error" role="alert">{error}</p>{/if}
</aside>

{#if moving}
  <Dialog label={moving === 'new-folder' ? 'New folder' : 'Move note'} title={moving === 'new-folder' ? 'create a note in a new folder' : 'move note'} onclose={() => (moving = null)}>
    <form id="folder-form" onsubmit={(e) => { e.preventDefault(); void saveFolder() }}>
      <!-- svelte-ignore a11y_autofocus -->
      <input autofocus aria-label="Destination folder" placeholder="Projects/Ideas" bind:value={destination} autocomplete="off" data-1p-ignore data-lpignore="true" />
    </form>
    {#snippet footer()}
      <button type="button" onclick={() => (moving = null)}>cancel</button>
      <button type="submit" form="folder-form" class="primary">{moving === 'new-folder' ? 'create' : 'move'}</button>
    {/snippet}
  </Dialog>
{/if}
