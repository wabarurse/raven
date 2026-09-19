<script lang="ts">
  // One note on the phone — port of the Expo app's app/notes/[id].tsx on the
  // shared editor. Header: files drawer, title (→ switcher), read/edit or
  // Done, actions. While editing, the formatting bar; otherwise the bottom
  // navigation (back/forward, switcher, new, tabs, outline). Sheets: actions,
  // attach, reuse attachment, tabs, quick switcher, outline & links, related items.
  import { tick, untrack } from 'svelte'
  import type { EditorMode } from 'strata-editor'
  import { BookOpen, ChevronLeft, ChevronRight, Ellipsis, ListTree, PanelLeft, Pencil, Plus, Search } from '@lucide/svelte'
  import { attachmentMarkdown } from '@notes-engine/attachments'
  import { buildNoteIndex, noteExcerpt } from '@notes-engine/knowledge'
  import { syncNow } from '@notes-engine/sync/scheduler'
  import AttachmentCatalog from '@ui/components/AttachmentCatalog.svelte'
  import LinkPicker from '@ui/components/LinkPicker.svelte'
  import NoteEditor from '@ui/features/notes/NoteEditor.svelte'
  import NotesList from '@ui/features/notes/NotesList.svelte'
  import QuickSwitcher from '@ui/features/notes/QuickSwitcher.svelte'
  import { createNote, deleteNote, updateNote, uploadFile, useNotes } from '@ui/lib/data.svelte'
  import type { EditorPosition, EditorSurfaceHandle } from '@ui/lib/editor/surface'
  import { exportNotePdf } from '@ui/lib/exportNotePdf'
  import { readJson, readString, writeJson, writeString } from '@ui/lib/storage'
  import FormattingBar from '../components/FormattingBar.svelte'
  import Sheet from '../components/Sheet.svelte'
  import { confirmDestructive } from '../lib/actionSheet.svelte'
  import { appVersion, device, dismissKeyboard, onAppState } from '../lib/device.svelte'
  import { nav } from '../lib/nav.svelte'
  import { workspace } from '../lib/workspace.svelte'

  let { id, offset }: { id: string; offset?: number } = $props()

  type Panel = 'menu' | 'outline' | 'switcher' | 'files' | 'tabs' | 'attachments' | 'attach'
  const notes = useNotes()
  const all = $derived(notes.data ?? [])
  const note = $derived(all.find((n) => n.id === id))
  const index = $derived(buildNoteIndex(all))
  let panel = $state<Panel | null>(null)
  let linking = $state(false)
  let editing = $state(false)
  let error = $state('')
  let attaching = $state(false)
  let retryAttachment = $state<'photo' | 'file' | null>(null)
  let attachmentQuery = $state('')
  let version = $state('')
  let modes = $state<Record<string, EditorMode>>(readJson('twozero.notes.modes', {}))
  let theme = $state<'dark' | 'light'>(readString('twozero.notes.theme') === 'light' ? 'light' : 'dark')
  const mode = $derived(modes[id] ?? 'live')
  const positions: Record<string, EditorPosition> = readJson('twozero.notes.positions', {})
  let handle: EditorSurfaceHandle | null = null
  let flush: () => Promise<void> = async () => {}
  let photoInput: HTMLInputElement | undefined = $state()
  let fileInput: HTMLInputElement | undefined = $state()

  // svelte-ignore state_referenced_locally
  workspace.visit(id)
  void appVersion().then((v) => (version = v))

  function blurEditor() { dismissKeyboard(); editing = false }
  $effect(() => { if (panel) untrack(blurEditor) })
  // Leaving the app ends editing and saves (the Expo app blurred its WebView).
  $effect(() => onAppState((active) => { if (!active) { blurEditor(); void flush() } }))

  function changeMode(next: EditorMode) {
    if (next === 'read') blurEditor()
    modes = { ...modes, [id]: next }
    writeJson('twozero.notes.modes', modes)
  }
  function setTheme(next: 'dark' | 'light') { theme = next; writeString('twozero.notes.theme', next) }
  const savePosition = (position: EditorPosition) => { positions[id] = position; writeJson('twozero.notes.positions', positions) }

  async function navigate(noteId: string, at?: number) {
    await flush()
    panel = null
    if (noteId === id) { if (at !== undefined) handle?.jump(at); return }
    nav.openNote(noteId, at)
  }
  async function newNote(title?: string) {
    try { const created = await createNote.run({ title: title?.trim() || undefined }); await navigate(created.id) } catch { error = 'Could not create note. Please retry.' }
  }
  async function travel(direction: 'back' | 'forward') {
    await flush()
    const next = workspace.travel(direction)
    if (next && next !== id) nav.openNote(next)
  }
  async function closeTab(tabId: string) {
    await flush()
    const next = workspace.close(tabId)
    if (tabId !== id) return
    if (next) nav.openNote(next)
    else nav.goTab('notes')
  }
  async function allFeatures() { await flush(); nav.goTab('notes') }
  async function localGraph() { await flush(); writeString('twozero.graph.pending-focus', 'note:' + id); nav.goTab('graph') }
  async function trash() {
    panel = null
    if (!(await confirmDestructive('Move note to Trash?', 'You can restore it from the Notes list.', 'Move to Trash'))) return
    await flush()
    await deleteNote.run(id).catch(() => {})
    workspace.close(id)
    nav.goTab('notes')
  }
  function exportPdf() {
    panel = null
    const current = note
    if (!current) return
    void flush().then(() => exportNotePdf({ ...current, content: handle?.view.state.doc.toString() ?? current.content }, all))
  }

  // ── attachments: the system photo picker / Files, like the Expo app's pickers ──
  function attach(kind: 'photo' | 'file') {
    if (attaching) return
    panel = null
    retryAttachment = null
    void tick().then(() => (kind === 'photo' ? photoInput : fileInput)?.click())
  }
  async function importFiles(kind: 'photo' | 'file', files: File[]) {
    if (!files.length) return
    const target = handle
    attaching = true
    error = ''
    const imported: string[] = [], failed: string[] = []
    for (const file of files) {
      try { imported.push(attachmentMarkdown(await uploadFile.run(file))) } catch { failed.push(file.name) }
    }
    if (target && target.view.dom.isConnected && imported.length) target.insert('\n' + imported.join('\n\n') + '\n')
    if (failed.length) { error = 'Could not import: ' + failed.join(', ') + '. Retry to select these files again.'; retryAttachment = kind }
    attaching = false
  }
  const picked = (kind: 'photo' | 'file') => (event: Event & { currentTarget: HTMLInputElement }) => {
    const input = event.currentTarget
    const files = Array.from(input.files ?? [])
    input.value = ''
    void importFiles(kind, files)
  }

  const tabNotes = $derived(workspace.state.tabs.map((tabId) => all.find((n) => n.id === tabId)).filter((n) => !!n))
  const meta = $derived(index.metadata.get(id))
  const unlinked = $derived(note ? all.filter((n) => n.id !== id && n.content.toLocaleLowerCase().includes(note.title.toLocaleLowerCase()) && !index.references.some((ref) => ref.sourceId === n.id && ref.targetId === id)) : [])
  const PANEL_TITLES: Record<Exclude<Panel, 'files' | 'switcher'>, string> = { outline: 'Outline & links', tabs: 'Open tabs', attachments: 'Reuse attachment', attach: 'Attach to note', menu: 'Note actions' }
</script>

<input bind:this={photoInput} type="file" aria-label="Choose photos" accept="image/*" multiple hidden onchange={picked('photo')} />
<input bind:this={fileInput} type="file" aria-label="Choose files" accept="application/pdf,image/*" multiple hidden onchange={picked('file')} />

{#if notes.isLoading}
  <div class="mobile-screen mobile-center"><p>Opening note…</p></div>
{:else if !note}
  <div class="mobile-screen mobile-center mobile-safe-top">
    <p>This note is in Trash or is unavailable.</p>
    <button type="button" class="mobile-text-button" onclick={() => nav.goTab('notes')}>Back to notes</button>
  </div>
{:else}
  <div class="mobile-screen mobile-note mobile-safe-top knowledge-theme-{theme}" class:is-light={theme === 'light'} class:is-editing={editing || device.keyboardVisible}>
    <header class="mobile-note-header">
      <button type="button" class="mobile-icon" aria-label="Note files" onclick={() => (panel = 'files')}><PanelLeft size={21} /></button>
      <button type="button" class="mobile-note-title" aria-label="Find or switch notes" onclick={() => (panel = 'switcher')}>{note.title.split('/').at(-1)}</button>
      {#if editing}
        <button type="button" class="mobile-text-button" aria-label="Dismiss keyboard" onclick={blurEditor}>Done</button>
      {:else}
        <button type="button" class="mobile-icon" aria-label={mode === 'read' ? 'Edit note' : 'Reading view'} onclick={() => changeMode(mode === 'read' ? 'live' : 'read')}>
          {#if mode === 'read'}<Pencil size={20} />{:else}<BookOpen size={20} />{/if}
        </button>
      {/if}
      <button type="button" class="mobile-icon" aria-label="Note actions" onclick={() => (panel = 'menu')}><Ellipsis size={21} /></button>
    </header>
    {#if error}<p role="alert" class="mobile-error">{error}</p>{/if}
    {#if retryAttachment}<button type="button" class="mobile-text-button" onclick={() => attach(retryAttachment!)}>Retry attachment</button>{/if}
    {#if attaching}<p role="progressbar" class="mobile-muted">Importing attachments…</p>{/if}
    <div class="mobile-note-body">
      <NoteEditor
        noteId={id}
        initialContent={note.content}
        {mode}
        {theme}
        onModeChange={changeMode}
        position={positions[id]}
        onPosition={savePosition}
        onNavigateToNote={(next, at) => void navigate(next, at)}
        onEditingChange={(value) => (editing = value)}
        onQuickSwitch={() => (panel = 'switcher')}
        onReady={(h, save) => { handle = h; flush = save; if (offset !== undefined && Number.isFinite(offset)) h.jump(offset) }}
      />
    </div>
    {#if editing}
      <FormattingBar {theme} oncommand={(name) => handle?.command(name)} onattach={() => (panel = 'attach')} ondismiss={blurEditor} />
    {:else if !device.keyboardVisible}
      <nav class="mobile-note-bottom" aria-label="Note navigation">
        <button type="button" class="mobile-icon" aria-label="Back" disabled={!workspace.state.back.length} onclick={() => void travel('back')}><ChevronLeft size={22} /></button>
        <button type="button" class="mobile-icon" aria-label="Forward" disabled={!workspace.state.forward.length} onclick={() => void travel('forward')}><ChevronRight size={22} /></button>
        <button type="button" class="mobile-icon" aria-label="Quick switcher" onclick={() => (panel = 'switcher')}><Search size={21} /></button>
        <button type="button" class="mobile-icon" aria-label="New note" onclick={() => void newNote()}><Plus size={22} /></button>
        <button type="button" class="mobile-icon" aria-label={'Open tabs, ' + workspace.state.tabs.length} onclick={() => (panel = 'tabs')}><span class="mobile-tab-count">{workspace.state.tabs.length}</span></button>
        <button type="button" class="mobile-icon" aria-label="Outline and links" onclick={() => (panel = 'outline')}><ListTree size={21} /></button>
      </nav>
    {/if}
  </div>

  {#if linking}<LinkPicker entityType="note" entityId={id} onclose={() => (linking = false)} />{/if}

  {#if panel === 'files'}
    <Sheet title="Note files" side onclose={() => (panel = null)}>
      <div class="knowledge-workspace knowledge-theme-dark mobile-drawer-list">
        <NotesList layout="full" vaultName="TwoZero" selectedNoteId={id} oncollapse={() => (panel = null)} onselect={(next, at) => { if (next) void navigate(next, at) }} />
      </div>
    </Sheet>
  {:else if panel === 'switcher'}
    <div class="mobile-quick">
      <QuickSwitcher {index} onclose={() => (panel = null)} onopen={(next) => void navigate(next)} />
    </div>
  {:else if panel}
    <Sheet title={PANEL_TITLES[panel]} onclose={() => (panel = null)}>
      {#if panel === 'attach'}
        <button type="button" class="mobile-row" disabled={attaching} onclick={() => attach('photo')}>Photo</button>
        <button type="button" class="mobile-row" disabled={attaching} onclick={() => attach('file')}>File</button>
        <button type="button" class="mobile-row" onclick={() => { attachmentQuery = ''; panel = 'attachments' }}>Reuse attachment</button>
      {:else if panel === 'menu'}
        {#each [['live', 'Live preview'], ['source', 'Source mode'], ['read', 'Reading view']] as const as [value, label] (value)}
          <button type="button" class="mobile-row" aria-pressed={mode === value} onclick={() => { changeMode(value); panel = null }}>{label}</button>
        {/each}
        <button type="button" class="mobile-row" onclick={() => void allFeatures()}>All features</button>
        <button type="button" class="mobile-row" onclick={() => { panel = null; void flush().then(() => syncNow()) }}>Sync now</button>
        <button type="button" class="mobile-row" onclick={() => { panel = null; handle?.command('find') }}>Find in note</button>
        <button type="button" class="mobile-row" disabled={mode === 'read' || attaching} onclick={() => attach('photo')}>Photo</button>
        <button type="button" class="mobile-row" disabled={mode === 'read' || attaching} onclick={() => attach('file')}>File</button>
        <button type="button" class="mobile-row" disabled={mode === 'read'} onclick={() => { attachmentQuery = ''; panel = 'attachments' }}>Reuse attachment</button>
        <button type="button" class="mobile-row" onclick={exportPdf}>Export PDF</button>
        <button type="button" class="mobile-row" onclick={() => void localGraph()}>Local graph</button>
        <button type="button" class="mobile-row" onclick={() => { panel = null; linking = true }}>Related items</button>
        <button type="button" class="mobile-row" onclick={() => updateNote.mutate(id, { is_bookmarked: !note.isBookmarked })}>{note.isBookmarked ? 'Remove bookmark' : 'Bookmark note'}</button>
        <button type="button" class="mobile-row" onclick={() => { setTheme(theme === 'dark' ? 'light' : 'dark'); panel = null }}>{theme === 'dark' ? 'Light theme' : 'Dark theme'}</button>
        <button type="button" class="mobile-row" onclick={() => { panel = null; void closeTab(id) }}>Close this tab</button>
        <button type="button" class="mobile-row is-destructive" onclick={() => void trash()}>Move to Trash</button>
        <p class="mobile-build">TwoZero {version}</p>
      {:else if panel === 'attachments'}
        <input class="mobile-search" aria-label="Search attachments" placeholder="Search attachments…" bind:value={attachmentQuery} />
        <div class="knowledge-workspace knowledge-theme-dark mobile-catalog">
          <AttachmentCatalog query={attachmentQuery} oninsert={(file) => { const target = handle; panel = null; void tick().then(() => target?.insert('\n' + attachmentMarkdown(file) + '\n')) }} />
        </div>
      {:else if panel === 'tabs'}
        {#each tabNotes as n (n.id)}
          <div class="mobile-tab-card" class:is-active={n.id === id}>
            <button type="button" aria-label={'Open ' + n.title} onclick={() => void navigate(n.id)}><strong>{n.title.split('/').at(-1)}</strong><small>{n.content.slice(0, 160) || 'Empty note'}</small></button>
            <button type="button" class="mobile-icon" aria-label={'Close ' + n.title} onclick={() => void closeTab(n.id)}>×</button>
          </div>
        {/each}
        <button type="button" class="mobile-row" onclick={() => void newNote()}>New note</button>
      {:else if panel === 'outline'}
        <h3 class="mobile-section">Outline</h3>
        {#each meta?.headings ?? [] as heading (heading.from)}
          <button type="button" class="mobile-row" style="padding-left: {16 + (heading.level - 1) * 12}px" onclick={() => { panel = null; handle?.jump(heading.from) }}>{heading.title}</button>
        {/each}
        <h3 class="mobile-section">Tags and aliases</h3>
        <p class="mobile-excerpt">{[...(meta?.tags.map((t) => '#' + t) ?? []), ...(meta?.aliases ?? [])].join(' · ') || 'None'}</p>
        {#each ['Backlinks', 'Outgoing links'] as const as label (label)}
          <h3 class="mobile-section">{label}</h3>
          {#each index.references.filter((ref) => (label === 'Backlinks' ? ref.targetId === id : ref.sourceId === id)) as ref, i (i)}
            {@const target = label === 'Backlinks' ? ref.sourceId : ref.targetId}
            <button type="button" class="mobile-row" disabled={!target} onclick={() => target && void navigate(target, label === 'Backlinks' ? ref.from : ref.destination)}>
              <span>{all.find((n) => n.id === target)?.title ?? ref.target}</span>
              <small>{noteExcerpt(all.find((n) => n.id === ref.sourceId)?.content ?? '', ref.from)}</small>
            </button>
          {/each}
        {/each}
        <h3 class="mobile-section">Unlinked mentions</h3>
        {#each unlinked as n (n.id)}
          <button type="button" class="mobile-row" onclick={() => void navigate(n.id, n.content.toLocaleLowerCase().indexOf(note.title.toLocaleLowerCase()))}>{n.title}</button>
        {/each}
        <button type="button" class="mobile-row" onclick={() => void localGraph()}>Open local graph</button>
      {/if}
    </Sheet>
  {/if}
{/if}
