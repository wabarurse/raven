<script lang="ts">
  // The notes workspace: explorer, note tabs (reorder by drag, drag onto the
  // editor to split), back/forward history, a split pane, the quick switcher,
  // attachment import/reuse, PDF export and the per-note view mode. Port of
  // v1's features/notes/NoteScreen.tsx; keyboard shortcuts are unchanged.
  import { ATTACHMENT_ACCEPT } from '@notes-engine/attachmentTypes'
  import { untrack } from 'svelte'
  import type { EditorMode } from 'strata-editor'
  import { ArrowLeft, ArrowRight, BookOpen, Braces, Code, Ellipsis, ExternalLink, FileText, Globe, Network, PanelLeftClose, PanelLeftOpen, Paperclip, PenLine, Plus, Search, Sparkles, SquareSplitHorizontal, X } from '@lucide/svelte'
  import { isRefineBusy, REFINE_MIN_SELECTION, startsBlock } from '@notes-engine/refine'
  import { showRefineRange } from '@notes-engine/refineHighlight'
  import { attachmentMarkdown } from '@notes-engine/attachments'
  import { buildNoteIndex } from '@notes-engine/knowledge'
  import { closeNote, GRAPH_TAB, hnoteTab, openNote, parseWorkspace, reorderTab, splitFromTab, tabEntityId, tabKind, travelNote, type NotesWorkspace } from '@notes-engine/workspace'
  import AttachmentCatalog from '../../components/AttachmentCatalog.svelte'
  import Menu from '../../components/ui/Menu.svelte'
  import MenuItem from '../../components/ui/MenuItem.svelte'
  import OptionSection from '../../components/ui/OptionSection.svelte'
  import OptionSwitch from '../../components/ui/OptionSwitch.svelte'
  import Segmented from '../../components/ui/Segmented.svelte'
  import PaneResizeHandle from '../../components/ui/PaneResizeHandle.svelte'
  import { app } from '../../lib/appState.svelte'
  import { createNote, updateNote, uploadFile, useHnotes, useNotes } from '../../lib/data.svelte'
  import type { EditorPosition, EditorSurfaceHandle } from '../../lib/editor/surface'
  import { exportNotePdf } from '../../lib/exportNotePdf'
  import { refineManager, refineView } from '../../lib/refine.svelte'
  import { openNoteLink } from '../../lib/shareLinks'
  import { readJson, readString, writeJson } from '../../lib/storage'
  import ErrorFallback from '../../components/ErrorFallback.svelte'
  import GraphPane from '../graph/GraphPane.svelte'
  import HnoteList from '../hnotes/HnoteList.svelte'
  import HnotePane from '../hnotes/HnotePane.svelte'
  import NoteEditor from './NoteEditor.svelte'
  import NotesList from './NotesList.svelte'
  import QuickSwitcher from './QuickSwitcher.svelte'
  import RefineStatus from './RefineStatus.svelte'

  const WORKSPACE_KEY = 'twozero.notes.workspace'
  /** DataTransfer type carried by a dragged tab. Deliberately NOT text/plain: CodeMirror would insert plain text on drop. */
  const TAB_DRAG_TYPE = 'application/x-twozero-note-tab'

  const notes = useNotes()
  const all = $derived(notes.data ?? [])
  let input: HTMLInputElement | undefined = $state()
  let attachmentEditor: EditorSurfaceHandle | null = null
  let reuse = $state(false)
  let reuseInput: HTMLInputElement | undefined = $state()
  $effect(() => { reuseInput?.focus() })
  let attachmentQuery = $state('')
  let importing = $state(false)
  let error = $state('')
  let workspace = $state<NotesWorkspace>(parseWorkspace(readString(WORKSPACE_KEY)))
  let modes = $state<Record<string, EditorMode>>(readJson('twozero.notes.modes', {}))
  let splitWidth = $state(50)
  let filesOpen = $state(true)
  let formatting = $state(false)
  const MODES = [{ value: 'live', label: 'Live', icon: PenLine }, { value: 'source', label: 'Source', icon: Code }, { value: 'read', label: 'Reading', icon: BookOpen }] as const satisfies readonly { value: EditorMode; label: string; icon: typeof PenLine }[]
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
  // One tab strip for notes, handwritten notes and the graph (2026-10-06):
  // the tab id says which (`tabKind`); only a note tab has a selected note.
  const activeKind = $derived(workspace.active ? tabKind(workspace.active) : undefined)
  const selectedNoteId = $derived(activeKind === 'note' ? workspace.active : undefined)
  const hnotes = useHnotes(() => workspace.tabs.some((id) => tabKind(id) === 'hnote'))
  let graphFocus = $state<{ target: string; token: number }>({ target: '', token: 0 })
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
    const active = selectedNoteId
    untrack(() => app.setSelected('notes', active))
  })
  // The rail follows the active tab's kind (and the handwritten list its selection);
  // the rail can still switch the sidebar on its own until the next tab change.
  $effect(() => {
    const kind = activeKind, active = workspace.active
    untrack(() => {
      if (kind === 'hnote' && active) { app.setSelected('hnotes', tabEntityId(active)); app.activeView = 'hnotes' }
      else if (kind === 'graph') app.activeView = 'graph'
      else if (kind === 'note' && app.activeView !== 'notes') app.activeView = 'notes'
    })
  })
  // Spotlight / deep links open a handwritten note (`app.openEntity`) → its tab.
  $effect(() => {
    void app.openRequest
    untrack(() => {
      const external = app.selectedByView.hnotes
      if (app.activeView === 'hnotes' && external && workspace.active !== hnoteTab(external)) workspace = openNote(workspace, hnoteTab(external))
    })
  })
  // The rail's Graph (or a deep link) → the graph tab; there is no graph sidebar to switch to instead.
  $effect(() => {
    if (app.activeView !== 'graph') return
    untrack(() => { if (workspace.active !== GRAPH_TAB) workspace = openNote(workspace, GRAPH_TAB) })
  })
  $effect(() => writeJson('twozero.notes.modes', modes))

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
      } else if (key === '\\' || key === 'j') { event.preventDefault(); filesOpen = !filesOpen }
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
    graphFocus = { target: selectedNoteId ? 'note:' + selectedNoteId : '', token: graphFocus.token + 1 }
    void flush()
    workspace = openNote(workspace, GRAPH_TAB)
  }
  function openHnote(id: string) {
    app.setSelected('hnotes', id)
    void flush()
    workspace = openNote(workspace, hnoteTab(id))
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
      try { imported.push(attachmentMarkdown(await uploadFile.run(file))) } catch (error) { failed.push(file.name + (error instanceof Error ? ` (${error.message})` : '')) }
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
  const canSplitTab = (id: string) => tabKind(id) === 'note' && workspace.tabs.filter((t) => tabKind(t) === 'note').length > 1 && id !== split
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

  function onReady(secondary: boolean, handle: EditorSurfaceHandle, save: () => Promise<void>, id: string) {
    if (secondary) {
      splitFlush = save; splitHandle = handle; splitNoteId = id
      if (pendingSplitJump !== undefined) { handle.jump(pendingSplitJump); pendingSplitJump = undefined }
    } else {
      mainHandle = handle; flush = save; mainNoteId = id
      if (pendingJump !== undefined) { handle.jump(pendingJump); pendingJump = undefined }
    }
    applyRefined(id)
    showShimmer(id)
  }

  function navigateSplit(next: string, offset?: number) {
    void splitFlush()
    if (next === split) { if (offset !== undefined) splitHandle?.jump(offset) }
    else { pendingSplitJump = offset; split = next }
  }

  // ── WAB-248: Refine — runs in the background (RefineManager); the overlay shows it on whichever pane holds the note ──
  const refine = refineManager()
  const refineJobs = $derived(refineView.snapshot.jobs)
  async function startRefine(id: string, secondary: boolean) {
    const handle = secondary ? splitHandle : mainHandle
    const note = all.find((n) => n.id === id)
    if (!refine || !handle || !note) return
    // ✦ on a running refine cancels it; on a finished one it refines again.
    if (refineJobs[id]) { const again = refineJobs[id].state.phase === 'applied'; refine.dismiss(id); if (!again) return }
    // Highlighted text refines on its own; otherwise the whole note. The highlight grows to whole
    // lines, so a half-sentence never goes to the model on its own.
    const selection = handle.view.state.selection.main
    const doc = handle.view.state.doc
    const range = selection.empty ? undefined : { from: doc.lineAt(selection.from).from, to: doc.lineAt(selection.to).to }
    await (secondary ? splitFlush() : flush())
    const source = range ? handle.view.state.sliceDoc(range.from, range.to) : handle.view.state.doc.toString()
    if (!source.trim()) { error = 'Write something first — Refine organizes the text already in the note.'; return }
    if (range && source.trim().length < REFINE_MIN_SELECTION) { error = 'Highlight a sentence or more — a few words give the model too little to work with.'; return }
    if ((modes[id] ?? 'live') === 'read') changeMode(id, 'live')
    refine.refine(id, source, note.title, range)
  }
  // Which note each pane's editor holds (set when it is ready — the handle lags a navigation).
  let mainNoteId: string | undefined
  let splitNoteId: string | undefined
  /** The editor showing this note right now, if any (main pane first). */
  const viewOf = (id: string) => (selectedNoteId === id && mainNoteId === id ? mainHandle : split === id && splitNoteId === id ? splitHandle : null)?.view
  /** A finished refine goes straight into the note — one undoable edit, editable at once; Revert puts `before` back. */
  function applyRefined(id: string) {
    const job = refine?.job(id)
    const view = viewOf(id)
    if (job?.state.phase !== 'review' || !view) return
    const { from, to } = job.range ?? { from: 0, to: view.state.doc.length }
    if (to > view.state.doc.length) return
    const before = view.state.sliceDoc(from, to)
    // A refined selection that starts or ends mid-line needs its own lines, or it joins the text around it.
    const lead = from > 0 && view.state.sliceDoc(from - 1, from) !== '\n' && startsBlock(job.state.output) ? '\n' : ''
    const tail = to < view.state.doc.length && view.state.sliceDoc(to, to + 1) !== '\n' ? '\n' : ''
    const insert = job.range ? lead + job.state.output.trimEnd() + tail : job.state.output
    view.dispatch({ changes: { from, to, insert }, userEvent: 'input.refine' })
    refine!.applied(id, before, { from, to: from + insert.length })
    view.focus()
  }
  function revertRefined(id: string) {
    const job = refine?.job(id)
    const view = viewOf(id)
    if (job?.state.phase !== 'applied' || !view) return
    // A whole-note refine reverts the whole note (anything typed since goes too); a selection reverts just that.
    const { from, to } = job.range ? job.state.range : { from: 0, to: view.state.doc.length }
    if (to <= view.state.doc.length) view.dispatch({ changes: { from, to, insert: job.state.before }, userEvent: 'input.refine.revert' })
    refine!.dismiss(id)
  }
  /** The text a running refine is rewriting shimmers in place — the selection, or the whole note. */
  function showShimmer(id: string) {
    const view = viewOf(id)
    if (!view) return
    const job = refine?.job(id)
    const lit = job && isRefineBusy(job)
    showRefineRange(view, lit ? (job.range ?? { from: 0, to: view.state.doc.length }) : null)
  }
  $effect(() => {
    const jobs = Object.values(refineJobs), main = selectedNoteId, side = split
    untrack(() => {
      for (const id of new Set([main, side, ...jobs.map((job) => job.noteId)])) if (id) showShimmer(id)
      for (const job of jobs) {
        if (job.state.phase === 'review') applyRefined(job.noteId)
        // The Refined · Revert bar belongs to the moment: it goes once you leave the note.
        else if (job.state.phase === 'applied' && job.noteId !== main && job.noteId !== side) refine?.dismiss(job.noteId)
      }
    })
  })

  type TabItem = { id: string; kind: 'note' | 'hnote' | 'graph'; title: string; icon: typeof FileText }
  const tabItems = $derived(workspace.tabs.flatMap((id): TabItem[] => {
    const kind = tabKind(id)
    if (kind === 'graph') return [{ id, kind, title: 'Graph', icon: Network }]
    if (kind === 'hnote') return [{ id, kind, title: (hnotes.data ?? []).find((h) => h.id === tabEntityId(id))?.title ?? 'Untitled', icon: PenLine }]
    const note = all.find((n) => n.id === id)
    return note ? [{ id, kind, title: note.title, icon: FileText }] : []
  }))
  // The tab strip scrolls sideways: keep the active tab in view (a newly opened note lands at the far end).
  let tabStrip: HTMLDivElement | undefined = $state()
  $effect(() => {
    if (workspace.active && tabItems.length) tabStrip?.querySelector('.knowledge-tab.is-active')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  })
  const splitOpen = $derived(!!split && split !== selectedNoteId)
  const words = $derived(selectedNote?.content.trim().split(/\s+/).filter(Boolean).length ?? 0)
  const backlinks = $derived(selectedNote ? index.references.filter((ref) => ref.targetId === selectedNote.id).length : 0)
</script>

{#snippet pane(id: string, secondary: boolean)}
  {@const note = all.find((n) => n.id === id)}
  {#if note}
    {@const mode = modes[id] ?? 'live'}
    <div class="knowledge-note-pane">
      <div class="knowledge-note-navigation">
        {#if !secondary}
          <button type="button" class="knowledge-icon" aria-label="Back" title="Navigate back" disabled={!workspace.back.length} onclick={() => travel('back')}><ArrowLeft size={16} /></button>
          <button type="button" class="knowledge-icon" aria-label="Forward" title="Navigate forward" disabled={!workspace.forward.length} onclick={() => travel('forward')}><ArrowRight size={16} /></button>
        {/if}
        {#if secondary}
          <select aria-label="Split note" class="knowledge-breadcrumb" value={id} onchange={(e) => (split = e.currentTarget.value)}>
            {#each all.filter((n) => n.id !== selectedNoteId) as n (n.id)}<option value={n.id}>{n.title}</option>{/each}
          </select>
        {:else}
          <span class="knowledge-breadcrumb">{note.title}</span>
        {/if}
        {#if refine}
          <button type="button" class="knowledge-icon" class:is-refining={!!refineJobs[id]} aria-label="Refine note" aria-pressed={!!refineJobs[id]} title={refineJobs[id] ? (isRefineBusy(refineJobs[id]) ? 'Cancel refine' : 'Refine again') : 'Refine — organize the note (or just the highlighted text) with Claude'} onclick={() => void startRefine(id, secondary)}><Sparkles size={16} /></button>
        {/if}
        <button type="button" class="knowledge-icon" title={mode === 'read' ? 'Click to edit (⌘E)' : 'Click to read (⌘E)'} aria-label={mode === 'read' ? 'Edit note' : 'Reading view'} onclick={() => changeMode(id, mode === 'read' ? 'live' : 'read')}>
          {#if mode === 'read'}<FileText size={17} />{:else}<BookOpen size={17} />{/if}
        </button>
        <!-- Options (picked from 6 mockups, 2026-10-06, option A): sections of the
             same parts the graph settings use. Switches keep the menu open. -->
        <Menu label={secondary ? 'Split note options' : 'Note options'} title="More options" class="knowledge-icon" contentClass="knowledge-options">
          {#snippet trigger()}<Ellipsis size={18} />{/snippet}
          <OptionSection label="View" />
          <Segmented class="is-full" label={secondary ? 'Split view mode' : 'View mode'} options={MODES} value={mode} onchange={(next) => changeMode(id, next)} />
          <OptionSwitch label="Formatting toolbar" icon={Braces} checked={formatting} onchange={(on) => (formatting = on)} />
          {#if !secondary}<OptionSwitch label="Split right" icon={SquareSplitHorizontal} closes checked={!!split} disabled={all.length < 2} onchange={(on) => (split = on ? all.find((n) => n.id !== selectedNoteId)?.id : undefined)} />{/if}
          <OptionSection label="Insert" />
          <MenuItem disabled={mode === 'read' || importing} onselect={() => pickAttachments(secondary ? splitHandle : mainHandle)}><Paperclip size={14} />Attach files…</MenuItem>
          <MenuItem disabled={mode === 'read'} onselect={() => { attachmentEditor = secondary ? splitHandle : mainHandle; attachmentQuery = ''; reuse = true }}><Search size={14} />Reuse attachment…</MenuItem>
          {#if refine}<MenuItem disabled={isRefineBusy(refineJobs[id])} onselect={() => void startRefine(id, secondary)}><Sparkles size={14} />Refine note or selection</MenuItem>{/if}
          <OptionSection label="Share" />
          <OptionSwitch label="Public link" icon={Globe} checked={note.isPublic} onchange={(on) => updateNote.mutate(note.id, { is_public: on })} />
          <MenuItem disabled={!note.isPublic} onselect={() => void (secondary ? splitFlush() : flush()).then(() => openNoteLink(note))}><ExternalLink size={14} />Open in browser</MenuItem>
          <MenuItem onselect={() => exportPdf(id, secondary)}><FileText size={14} />Export PDF…</MenuItem>
          <OptionSection label="Go" />
          <MenuItem onselect={openQuick}><Search size={14} />Quick switcher<kbd>⌘O</kbd></MenuItem>
          <MenuItem onselect={openGraph}><Network size={14} />Local graph</MenuItem>
        </Menu>
        {#if secondary}<button type="button" class="knowledge-icon" aria-label="Close split" onclick={() => { void splitFlush(); split = undefined }}><X size={16} /></button>{/if}
      </div>
      <svelte:boundary>
        <div class="note-scroll-container refine-host flex min-h-0 flex-1 flex-col">
          {#if refineJobs[id]}
            <RefineStatus noteId={id} onrevert={() => revertRefined(id)} />
          {/if}
          {#key id}
            <NoteEditor
              noteId={id}
              initialContent={note.content}
              {mode}
              toolbar={formatting}
              onModeChange={(next) => changeMode(id, next)}
              position={positions[id]}
              onPosition={(position) => savePosition(id, position)}
              onNavigateToNote={secondary ? navigateSplit : navigate}
              onReady={(handle, save) => onReady(secondary, handle, save, id)}
            />
          {/key}
        </div>
        {#snippet failed(e, reset)}<ErrorFallback error={e} {reset} />{/snippet}
      </svelte:boundary>
    </div>
  {/if}
{/snippet}

<div class="knowledge-workspace knowledge-theme-dark">
  <!-- Top-left-area pick (2026-10-06): the sidebar toggle sits beside the
       traffic lights and stays there whether the explorer is open or hidden. -->
  <button type="button" class="knowledge-icon knowledge-sidebar-toggle" aria-label={filesOpen ? 'Hide sidebar' : 'Show sidebar'} title={filesOpen ? 'Hide sidebar (⌘\\)' : 'Show sidebar (⌘\\)'} onclick={() => (filesOpen = !filesOpen)}>{#if filesOpen}<PanelLeftClose size={17} />{:else}<PanelLeftOpen size={17} />{/if}</button>
  <input bind:this={input} type="file" aria-label="Attach images, videos or PDFs" accept={ATTACHMENT_ACCEPT} multiple hidden onchange={(event) => { const el = event.currentTarget; const files = Array.from(el.files ?? []); el.value = ''; void importFiles(files) }} />
  {#if reuse}
    <div class="knowledge-dialog-backdrop" role="presentation" onmousedown={() => (reuse = false)}>
      <div role="dialog" tabindex="-1" aria-label="Reuse attachment" class="knowledge-dialog" onmousedown={(e) => e.stopPropagation()}>
        <h2>Reuse attachment</h2>
        <input bind:this={reuseInput} aria-label="Search attachments" placeholder="Search attachments…" bind:value={attachmentQuery} />
        <AttachmentCatalog query={attachmentQuery} oninsert={(file) => { attachmentEditor?.insert('\n' + attachmentMarkdown(file) + '\n'); reuse = false }} />
        <button type="button" onclick={() => (reuse = false)}>Cancel</button>
      </div>
    </div>
  {/if}
  {#if filesOpen}{#if app.activeView === 'hnotes'}<HnoteList selectedId={app.selectedByView.hnotes} onselect={openHnote} />{:else}<NotesList {selectedNoteId} onselect={navigate} />{/if}{/if}
  <div class="knowledge-main">
    {#if importing}<p role="status">Importing attachments…</p>{/if}
    {#if error && !quick}<p role="alert">{error}</p>{/if}
    <div class="knowledge-tab-bar" class:is-sidebar-hidden={!filesOpen} data-tauri-drag-region>
      <div
        bind:this={tabStrip}
        class="knowledge-tabs"
        role="tablist"
        aria-label="Open items"
        tabindex="-1"
        ondragover={dragOverTabs}
        ondragleave={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) { dropTab = undefined; overTabs = false } }}
        ondrop={dropOnTabs}
      >
        {#each tabItems as tab (tab.id)}
          <div
            data-tab={tab.id}
            draggable="true"
            role="presentation"
            class="knowledge-tab {tab.id === workspace.active ? 'is-active' : ''}{tab.id === dragging ? ' is-dragging' : ''}{dropTab?.id === tab.id ? ' is-drop-' + dropTab.side : ''}"
            ondragstart={(event) => { event.dataTransfer?.setData(TAB_DRAG_TYPE, tab.id); if (event.dataTransfer) event.dataTransfer.effectAllowed = 'move'; dragging = tab.id }}
            ondragend={endTabDrag}
          >
            <button type="button" role="tab" aria-selected={tab.id === workspace.active} draggable="true" onclick={() => navigate(tab.id)}>{#if tab.kind === 'note' && refineJobs[tab.id]}<Sparkles size={13} class="refine-tab-mark {isRefineBusy(refineJobs[tab.id]) ? 'is-busy' : ''}" aria-label={isRefineBusy(refineJobs[tab.id]) ? 'Refining' : 'Refined'} />{:else}<tab.icon size={13} />{/if}<span>{tab.title}</span></button>
            <button type="button" aria-label={'Close ' + tab.title} class="knowledge-tab-close" onclick={() => { void flush(); workspace = closeNote(workspace, tab.id) }}><X size={13} /></button>
          </div>
        {/each}
      </div>
      <button type="button" class="knowledge-icon" aria-label="New tab" title="New note in a tab" onclick={newNote}><Plus size={18} /></button>
      <div class="knowledge-tab-space" data-tauri-drag-region></div>
      <button type="button" class="knowledge-icon" aria-label="Local graph" title="Local graph" onclick={openGraph}><Network size={17} /></button>
    </div>
    <div class="knowledge-pane-group flex min-h-0 flex-1 overflow-hidden" role="presentation" style={splitOpen ? `--note-pane-width: ${splitWidth}%` : undefined} ondragover={dragOverPanes} ondrop={dropOnPanes}>
      {#if dragging && !overTabs && selectedNote && canSplitTab(dragging)}
        <div class="knowledge-drop-zone" data-testid="tab-drop-zone"><div><span>Drop to open in split pane</span></div></div>
      {/if}
      {#if activeKind === 'graph'}
        <GraphPane focus={graphFocus} />
      {:else if activeKind === 'hnote' && workspace.active}
        {#key workspace.active}<HnotePane id={tabEntityId(workspace.active)} />{/key}
      {:else if selectedNote}
        <!-- `selectedNoteId`, not `selectedNote.id`: a snippet argument re-evaluates while this branch tears down. -->
        {@render pane(selectedNoteId ?? '', false)}
      {:else if app.activeView === 'hnotes'}
        <div class="knowledge-empty">
          <PenLine size={40} strokeWidth={1} />
          <h2>Select a handwritten note</h2>
          <p>Handwritten notes are written on your iPad and shown here.</p>
        </div>
      {:else}
        <div class="knowledge-empty">
          <FileText size={40} strokeWidth={1} />
          <h2>No file is open</h2>
          <button type="button" onclick={newNote}>Create a new note</button>
          <button type="button" onclick={openQuick}>Open a note <kbd>⌘ O</kbd></button>
        </div>
      {/if}
      {#if activeKind === 'note' && splitOpen && split}
        <div class="knowledge-split flex min-w-0 flex-1 border-l border-neutral-700">
          <PaneResizeHandle label="Resize split pane" value={splitWidth} min={25} max={75} percentage onchange={(value) => (splitWidth = value)} />
          {@render pane(split, true)}
        </div>
      {/if}
    </div>
    {#if activeKind !== 'graph' && activeKind !== 'hnote'}
    <footer class="knowledge-status">
      <span>{backlinks} backlinks</span>
      <span>{selectedNote ? modes[selectedNote.id] === 'source' ? 'Source mode' : modes[selectedNote.id] === 'read' ? 'Reading' : 'Live Preview' : ''}</span>
      <span>{words} words</span>
      <span>{selectedNote?.content.length ?? 0} characters</span>
    </footer>
    {/if}
  </div>
  {#if quick}
    <QuickSwitcher {index} onclose={() => (quick = false)} onopen={(id) => { navigate(id); quick = false }} />
  {/if}
</div>
