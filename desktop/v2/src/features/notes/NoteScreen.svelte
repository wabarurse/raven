<script lang="ts">
  // The notes workspace: explorer, note tabs (reorder by drag, drag onto the
  // editor to split), back/forward history, a split pane, the quick switcher,
  // attachment import/reuse, PDF export and the per-note view mode. Port of
  // v1's features/notes/NoteScreen.tsx; keyboard shortcuts are unchanged.
  import { untrack } from 'svelte'
  import type { EditorMode } from 'strata-editor'
  import { ArrowLeft, ArrowRight, BookOpen, Braces, ChevronDown, Ellipsis, FileText, Network, PanelLeftOpen, Plus, Search, X } from '@lucide/svelte'
  import { attachmentMarkdown } from '@notes-engine/attachments'
  import { buildNoteIndex } from '@notes-engine/knowledge'
  import { closeNote, openNote, parseWorkspace, reorderTab, splitFromTab, travelNote, type NotesWorkspace } from '@notes-engine/workspace'
  import AttachmentCatalog from '../../components/AttachmentCatalog.svelte'
  import Dialog from '../../components/ui/Dialog.svelte'
  import Menu from '../../components/ui/Menu.svelte'
  import MenuItem from '../../components/ui/MenuItem.svelte'
  import MenuSeparator from '../../components/ui/MenuSeparator.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import Select from '../../components/ui/Select.svelte'
  import { app } from '../../lib/appState.svelte'
  import { createNote, uploadFile, useNotes } from '../../lib/data.svelte'
  import type { EditorPosition, EditorSurfaceHandle } from '../../lib/editor/surface'
  import { exportNotePdf } from '../../lib/exportNotePdf'
  import { readJson, readString, writeJson, writeString } from '../../lib/storage'
  import NoteEditor from './NoteEditor.svelte'
  import NotesList from './NotesList.svelte'
  import QuickSwitcher from './QuickSwitcher.svelte'

  const WORKSPACE_KEY = 'twozero.notes.workspace'
  /** DataTransfer type carried by a dragged tab. Deliberately NOT text/plain: CodeMirror would insert plain text on drop. */
  const TAB_DRAG_TYPE = 'application/x-twozero-note-tab'
  const MODE_LABEL: Record<EditorMode, string> = { live: 'live preview', source: 'source', read: 'reading' }

  const notes = useNotes()
  const all = $derived(notes.data ?? [])
  let input: HTMLInputElement | undefined = $state()
  let attachmentEditor: EditorSurfaceHandle | null = null
  let reuse = $state(false)
  let attachmentQuery = $state('')
  let importing = $state(false)
  let error = $state('')
  let workspace = $state<NotesWorkspace>(parseWorkspace(readString(WORKSPACE_KEY)))
  let modes = $state<Record<string, EditorMode>>(readJson('twozero.notes.modes', {}))
  let theme = $state<'dark' | 'light'>(readString('twozero.notes.theme') === 'light' ? 'light' : 'dark')
  let splitWidth = $state(50)
  let filesOpen = $state(true)
  let formatting = $state(false)
  let split = $state<string | undefined>()
  let dragging = $state<string | undefined>()
  let dropTab = $state<{ id: string; side: 'before' | 'after' } | undefined>()
  let overTabs = $state(false)
  let quick = $state(false)
  let mainHandle: EditorSurfaceHandle | null = null
  let splitHandle: EditorSurfaceHandle | null = null
  let flush: () => Promise<void> = async () => {}
  let splitFlush: () => Promise<void> = async () => {}
  const flushAll = () => Promise.all([flush(), splitFlush()]).then(() => {})
  let pendingJump: number | undefined
  let pendingSplitJump: number | undefined
  const positions: Record<string, EditorPosition> = readJson('twozero.notes.positions', {})
  const selectedNoteId = $derived(workspace.active)
  const selectedNote = $derived(all.find((n) => n.id === selectedNoteId))
  const index = $derived(buildNoteIndex(all))
  let syncingSelection: string | undefined

  // Spotlight/graph select a note from outside → open it here; otherwise publish ours.
  $effect(() => {
    const external = app.selectedByView.notes
    if (!notes.isSuccess) return
    untrack(() => {
      if (external && external !== workspace.active && external !== syncingSelection && all.some((n) => n.id === external)) workspace = openNote(workspace, external)
      else if (!external && workspace.active && all.some((n) => n.id === workspace.active)) app.setSelected('notes', workspace.active)
    })
  })
  $effect(() => {
    writeJson(WORKSPACE_KEY, workspace)
    syncingSelection = workspace.active
    const active = workspace.active
    untrack(() => app.setSelected('notes', active))
  })
  $effect(() => writeJson('twozero.notes.modes', modes))
  $effect(() => writeString('twozero.notes.theme', theme))

  function newNote() {
    createNote.run({}).then((note) => navigate(note.id), () => {})
  }

  function openQuick() {
    quick = true
  }

  $effect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return
      const mod = event.metaKey || event.ctrlKey
      if (mod && event.key.toLowerCase() === 'o') { event.preventDefault(); openQuick(); return }
      if (event.key === 'Escape' && quick) { quick = false; return }
      if (!mod) return
      const key = event.key.toLowerCase()
      if (key === 'w' && workspace.active) { event.preventDefault(); void flushAll(); workspace = closeNote(workspace, workspace.active) }
      else if (key === 'n') { event.preventDefault(); newNote() }
      else if (event.ctrlKey && event.key === 'Tab') {
        event.preventDefault()
        const at = workspace.tabs.indexOf(workspace.active ?? '')
        const id = workspace.tabs[(at + (event.shiftKey ? -1 : 1) + workspace.tabs.length) % workspace.tabs.length]
        if (id) navigate(id)
      } else if (key === '\\') { event.preventDefault(); filesOpen = !filesOpen }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  })

  function navigate(id: string, offset?: number) {
    if (!id) { workspace = closeNote(workspace, workspace.active ?? ''); return }
    void flush()
    if (id === workspace.active) { if (offset !== undefined) mainHandle?.jump(offset); return }
    pendingJump = offset
    workspace = openNote(workspace, id)
  }
  function travel(direction: 'back' | 'forward') {
    void flush()
    workspace = travelNote(workspace, direction)
  }
  const changeMode = (id: string, mode: EditorMode) => { modes = { ...modes, [id]: mode } }
  function openGraph() {
    writeString('twozero.graph.pending-focus', selectedNoteId ? 'note:' + selectedNoteId : '')
    app.setActiveView('graph')
  }
  const savePosition = (id: string, position: EditorPosition) => { positions[id] = position; writeJson('twozero.notes.positions', positions) }

  // ── attachments ─────────────────────────────────────────────────────────
  function pickAttachments(handle: EditorSurfaceHandle | null) {
    attachmentEditor = handle
    input?.click()
  }
  async function importFiles(files: File[]) {
    const editor = attachmentEditor
    if (!editor || !files.length) return
    importing = true
    error = ''
    const imported: string[] = [], failed: string[] = []
    for (const file of files) {
      try { imported.push(attachmentMarkdown(await uploadFile.run(file))) } catch { failed.push(file.name) }
    }
    if (editor.view.dom.isConnected && imported.length) editor.insert('\n' + imported.join('\n\n') + '\n')
    if (failed.length) error = 'Could not import: ' + failed.join(', ') + '. Use Attach files to retry.'
    importing = false
  }

  // ── WAB-228: tab drag → reorder, or drop on the editor to split ─────────
  // `dragging` mirrors the DataTransfer payload because the engine hides getData() until drop.
  const draggedTab = (event: DragEvent) => event.dataTransfer?.types.includes(TAB_DRAG_TYPE) ? dragging || event.dataTransfer.getData(TAB_DRAG_TYPE) || undefined : undefined
  const endTabDrag = () => { dragging = undefined; dropTab = undefined; overTabs = false }
  // A dragged tab takes the slot of the tab it lands on; the target shifts toward the dragged tab's old position.
  const slotSide = (id: string, target: string) => workspace.tabs.indexOf(id) > workspace.tabs.indexOf(target) ? 'before' as const : 'after' as const
  const tabUnder = (event: DragEvent) => (event.target as HTMLElement).closest<HTMLElement>('[data-tab]')?.dataset.tab
  function dragOverTabs(event: DragEvent) {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.dataTransfer!.dropEffect = 'move'; overTabs = true
    const target = tabUnder(event)
    const next = target && target !== id ? { id: target, side: slotSide(id, target) } : undefined
    if (dropTab?.id !== next?.id || dropTab?.side !== next?.side) dropTab = next
  }
  function dropOnTabs(event: DragEvent) {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.stopPropagation()
    const target = tabUnder(event)
    if (target && target !== id) workspace = reorderTab(workspace, id, target, slotSide(id, target))
    endTabDrag()
  }
  const canSplitTab = (id: string) => workspace.tabs.length > 1 && id !== split
  function dragOverPanes(event: DragEvent) {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.dataTransfer!.dropEffect = canSplitTab(id) ? 'move' : 'none'; overTabs = false
  }
  function dropOnPanes(event: DragEvent) {
    const id = draggedTab(event); if (!id) return
    event.preventDefault(); event.stopPropagation()
    endTabDrag()
    if (!canSplitTab(id)) return
    void flushAll()
    const result = splitFromTab(workspace, id, split)
    if (result.workspace !== workspace) workspace = result.workspace
    split = result.split
  }

  function exportPdf(id: string, secondary: boolean) {
    const note = all.find((n) => n.id === id)
    if (!note) return
    void (secondary ? splitFlush() : flush()).then(() => exportNotePdf({ ...note, content: (secondary ? splitHandle : mainHandle)?.view.state.doc.toString() ?? note.content }, all))
  }

  function onReady(secondary: boolean, handle: EditorSurfaceHandle, save: () => Promise<void>) {
    if (secondary) {
      splitFlush = save; splitHandle = handle
      if (pendingSplitJump !== undefined) { handle.jump(pendingSplitJump); pendingSplitJump = undefined }
    } else {
      mainHandle = handle; flush = save
      if (pendingJump !== undefined) { handle.jump(pendingJump); pendingJump = undefined }
    }
  }

  function navigateSplit(next: string, offset?: number) {
    void splitFlush()
    if (next === split) { if (offset !== undefined) splitHandle?.jump(offset) }
    else { pendingSplitJump = offset; split = next }
  }

  const tabNotes = $derived(workspace.tabs.map((id) => all.find((note) => note.id === id)).filter((note) => !!note))
  const splitOpen = $derived(!!split && split !== selectedNoteId)
  const splitOptions = $derived(all.filter((n) => n.id !== selectedNoteId).map((n) => ({ value: n.id, label: n.title })))
  const words = $derived(selectedNote?.content.trim().split(/\s+/).filter(Boolean).length ?? 0)
  const backlinks = $derived(selectedNote ? index.references.filter((ref) => ref.targetId === selectedNote.id).length : 0)
</script>

{#snippet pane(id: string, secondary: boolean)}
  {@const note = all.find((n) => n.id === id)}
  {#if note}
    {@const mode = modes[id] ?? 'live'}
    <div class="note-pane">
      <div class="note-nav">
        {#if !secondary}
          <button type="button" class="icon-button" aria-label="Back" title="navigate back" disabled={!workspace.back.length} onclick={() => travel('back')}><ArrowLeft size={14} /></button>
          <button type="button" class="icon-button" aria-label="Forward" title="navigate forward" disabled={!workspace.forward.length} onclick={() => travel('forward')}><ArrowRight size={14} /></button>
        {/if}
        {#if secondary}
          <Select label="Split note" showLabel={false} class="note-breadcrumb" value={id} options={splitOptions} onchange={(value) => (split = value)} />
        {:else}
          <span class="note-breadcrumb">{#if note.title.includes('/')}<span class="muted">{note.title.slice(0, note.title.lastIndexOf('/')) + ' / '}</span>{/if}{note.title.split('/').at(-1)}</span>
        {/if}
        <button type="button" class="icon-button" title={mode === 'read' ? 'click to edit (⌘E)' : 'click to read (⌘E)'} aria-label={mode === 'read' ? 'Edit note' : 'Reading view'} onclick={() => changeMode(id, mode === 'read' ? 'live' : 'read')}>
          {#if mode === 'read'}<FileText size={14} />{:else}<BookOpen size={14} />{/if}
        </button>
        <Menu label={secondary ? 'Split note options' : 'Note options'} title="more options" align="end">
          {#snippet trigger()}<Ellipsis size={15} />{/snippet}
          <div class="menu-heading">view mode</div>
          {#each ['live', 'source', 'read'] as const as value (value)}
            <MenuItem checked={mode === value} onselect={() => changeMode(id, value)}>{MODE_LABEL[value]}</MenuItem>
          {/each}
          <MenuSeparator />
          <MenuItem disabled={mode === 'read' || importing} onselect={() => pickAttachments(secondary ? splitHandle : mainHandle)}>attach files…</MenuItem>
          <MenuItem disabled={mode === 'read'} onselect={() => { attachmentEditor = secondary ? splitHandle : mainHandle; attachmentQuery = ''; reuse = true }}>reuse attachment…</MenuItem>
          <MenuItem onselect={() => (formatting = !formatting)}><Braces size={13} />{formatting ? 'hide formatting toolbar' : 'show formatting toolbar'}</MenuItem>
          <MenuItem disabled={all.length < 2} onselect={() => (split = split ? undefined : all.find((n) => n.id !== selectedNoteId)?.id)}>split right</MenuItem>
          <MenuItem onselect={openQuick}><Search size={13} />quick switcher</MenuItem>
          <MenuSeparator />
          <MenuItem onselect={openGraph}><Network size={13} />open local graph</MenuItem>
          <MenuSeparator />
          <MenuItem onselect={() => exportPdf(id, secondary)}>export pdf</MenuItem>
          <MenuItem onselect={() => (theme = theme === 'dark' ? 'light' : 'dark')}>{theme === 'dark' ? 'light theme' : 'dark theme'}</MenuItem>
        </Menu>
        {#if secondary}<button type="button" class="icon-button" aria-label="Close split" title="close split" onclick={() => { void splitFlush(); split = undefined }}><X size={14} /></button>{/if}
      </div>
      <svelte:boundary>
        <div class="note-scroll">
          {#key id}
            <NoteEditor
              noteId={id}
              initialContent={note.content}
              {mode}
              {theme}
              toolbar={formatting}
              onModeChange={(next) => changeMode(id, next)}
              position={positions[id]}
              onPosition={(position) => savePosition(id, position)}
              onNavigateToNote={secondary ? navigateSplit : navigate}
              onReady={(handle, save) => onReady(secondary, handle, save)}
            />
          {/key}
        </div>
        {#snippet failed(e, reset)}
          <div class="error-fallback"><p class="notice error" role="alert">{e instanceof Error ? e.message : 'An unexpected error occurred'}</p><button type="button" onclick={reset}>try again</button></div>
        {/snippet}
      </svelte:boundary>
    </div>
  {/if}
{/snippet}

<div class="notes-screen notes-theme-{theme}">
  <input bind:this={input} type="file" aria-label="Attach images or PDFs" accept="image/*,application/pdf" multiple hidden onchange={(event) => { const el = event.currentTarget; const files = Array.from(el.files ?? []); el.value = ''; void importFiles(files) }} />
  {#if filesOpen}<NotesList {selectedNoteId} onselect={navigate} oncollapse={() => (filesOpen = false)} />{/if}
  <div class="notes-main">
    {#if importing}<p class="notice" role="status">importing attachments…</p>{/if}
    {#if error && !quick}<p class="notice error" role="alert">{error}</p>{/if}
    <div class="note-tab-bar">
      {#if !filesOpen}<button type="button" class="icon-button" aria-label="Open file explorer" title="open file explorer" onclick={() => (filesOpen = true)}><PanelLeftOpen size={14} /></button>{/if}
      <div
        class="note-tabs"
        role="tablist"
        aria-label="Open notes"
        tabindex="-1"
        ondragover={dragOverTabs}
        ondragleave={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) { dropTab = undefined; overTabs = false } }}
        ondrop={dropOnTabs}
      >
        {#each tabNotes as note (note.id)}
          <div
            data-tab={note.id}
            draggable="true"
            role="presentation"
            class="note-tab {dropTab?.id === note.id ? 'is-drop-' + dropTab.side : ''}"
            class:is-active={note.id === selectedNoteId}
            class:is-dragging={note.id === dragging}
            ondragstart={(event) => { event.dataTransfer?.setData(TAB_DRAG_TYPE, note.id); if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move'; dragging = note.id }}
            ondragend={endTabDrag}
          >
            <button type="button" role="tab" aria-selected={note.id === selectedNoteId} draggable="true" onclick={() => navigate(note.id)}><span>{note.title.split('/').at(-1)}</span></button>
            <button type="button" class="tab-close" aria-label={'Close ' + note.title} onclick={() => { void flush(); workspace = closeNote(workspace, note.id) }}><X size={12} /></button>
          </div>
        {/each}
      </div>
      <button type="button" class="icon-button" aria-label="New tab" title="new note in a tab" onclick={newNote}><Plus size={14} /></button>
      <button type="button" class="icon-button" aria-label="Quick switcher" title="quick switcher (⌘O)" onclick={openQuick}><ChevronDown size={14} /></button>
      <div class="tab-space"></div>
      <button type="button" class="icon-button" aria-label="Local graph" title="local graph" onclick={openGraph}><Network size={14} /></button>
    </div>
    <div class="pane-group" role="presentation" style={splitOpen ? `--note-pane-width: ${splitWidth}%` : undefined} ondragover={dragOverPanes} ondrop={dropOnPanes}>
      {#if dragging && !overTabs && selectedNote && canSplitTab(dragging)}
        <div class="drop-zone" data-testid="tab-drop-zone"><div><span>drop to open in split pane</span></div></div>
      {/if}
      {#if selectedNote}
        {@render pane(selectedNote.id, false)}
      {:else if notes.isSuccess}
        <div class="empty-pane">
          <FileText size={32} strokeWidth={1} />
          <h2>no file is open</h2>
          <button type="button" class="text-button" onclick={newNote}>create a new note</button>
          <button type="button" class="text-button" onclick={openQuick}>open a note <kbd>⌘ O</kbd></button>
        </div>
      {/if}
      {#if splitOpen && split}
        <div class="split-pane">
          <PaneResizeHandle label="Resize split pane" value={splitWidth} min={25} max={75} percentage onchange={(value) => (splitWidth = value)} class="split-resizer" />
          {@render pane(split, true)}
        </div>
      {/if}
    </div>
    <footer class="footer-bar status-bar">
      <span>{backlinks} backlinks</span>
      <span>{selectedNote ? MODE_LABEL[modes[selectedNote.id] ?? 'live'] : ''}</span>
      <span>{words} words</span>
      <span>{selectedNote?.content.length ?? 0} characters</span>
    </footer>
  </div>
</div>

{#if reuse}
  <Dialog label="Reuse attachment" title="reuse attachment" onclose={() => (reuse = false)}>
    <!-- svelte-ignore a11y_autofocus -->
    <input autofocus aria-label="Search attachments" placeholder="search attachments…" bind:value={attachmentQuery} autocomplete="off" data-1p-ignore data-lpignore="true" />
    <div class="reuse-list"><AttachmentCatalog query={attachmentQuery} oninsert={(file) => { attachmentEditor?.insert('\n' + attachmentMarkdown(file) + '\n'); reuse = false }} /></div>
    {#snippet footer()}<button type="button" onclick={() => (reuse = false)}>cancel</button>{/snippet}
  </Dialog>
{/if}

{#if quick}
  <QuickSwitcher {index} onclose={() => (quick = false)} onopen={(id) => { navigate(id); quick = false }} />
{/if}
