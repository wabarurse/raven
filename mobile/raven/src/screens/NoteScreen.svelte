<script lang="ts">
  // One note on the phone: back to the list, the shared editor (live preview,
  // with a reading-view toggle), the formatting bar while editing, and one
  // actions sheet — find, attach, bookmark, publish, open the web page, export
  // PDF, delete.
  import { ATTACHMENT_ACCEPT, MEDIA_ACCEPT } from '@notes-engine/attachmentTypes'
  import { tick, untrack } from 'svelte'
  import { fade } from 'svelte/transition'
  import type { EditorMode } from 'strata-editor'
  import { BookOpen, ChevronLeft, Ellipsis, Pencil } from '@lucide/svelte'
  import { attachmentMarkdown } from '@notes-engine/attachments'
  import NoteEditor from '@ui/features/notes/NoteEditor.svelte'
  import { installDoubleTap } from '../lib/doubleTap'
  import { installTableCellLongPress } from '../lib/longPress'
  import { deleteNote, updateNote, uploadFile, useNotes } from '@ui/lib/data.svelte'
  import type { EditorPosition, EditorSurfaceHandle } from '@ui/lib/editor/surface'
  import { exportNotePdf } from '@ui/lib/exportNotePdf'
  import { openNoteLink } from '@ui/lib/shareLinks'
  import { readJson, writeJson } from '@ui/lib/storage'
  import FormattingBar from '../components/FormattingBar.svelte'
  import Sheet from '../components/Sheet.svelte'
  import { confirmDestructive } from '../lib/actionSheet.svelte'
  import { dismissKeyboard, onAppState } from '../lib/device.svelte'
  import { impact, notify } from '../lib/haptics'
  import { nav } from '../lib/nav.svelte'

  let { id, offset, initialMode, focusBody = false }: {
    id: string
    offset?: number
    /** What a fresh open starts in — reading for a list tap, editing for a new note. */
    initialMode?: 'read' | 'live'
    /** Put the caret at the end of the body and raise the keyboard (a new note). */
    focusBody?: boolean
  } = $props()

  const notes = useNotes()
  const all = $derived(notes.data ?? [])
  const note = $derived(all.find((n) => n.id === id))
  let panel = $state<'menu' | 'attach' | null>(null)
  let editing = $state(false)
  let error = $state('')
  let attaching = $state(false)
  let retryAttachment = $state<'photo' | 'file' | null>(null)
  // Reading view is the only other mode on the phone (source mode is desktop-only).
  // A note you tapped in the list opens in reading view: tapping a row should
  // never drop a caret mid-word in the title with the keyboard up.
  let modes = $state<Record<string, EditorMode>>(readJson('twozero.notes.modes', {}))
  const stored = $derived(modes[id])
  const mode = $derived<EditorMode>((stored ?? initialMode ?? 'read') === 'read' ? 'read' : 'live')
  /** Briefly dimmed while reading ⇄ edit swaps, so it is a fade and not a cut. */
  let swapping = $state(false)
  /** The H1 has scrolled out of the editor, so the header says the title instead. */
  let scrolled = $state(false)
  const positions: Record<string, EditorPosition> = readJson('twozero.notes.positions', {})
  let handle: EditorSurfaceHandle | null = null
  let flush: () => Promise<void> = async () => {}
  let photoInput: HTMLInputElement | undefined = $state()
  let fileInput: HTMLInputElement | undefined = $state()

  function blurEditor() { dismissKeyboard(); editing = false }
  /** Offset of the first character after the note's title line. */
  const bodyStart = (doc: string) => { const nl = doc.indexOf('\n'); return nl < 0 ? doc.length : Math.min(doc.length, nl + 1) }
  $effect(() => { if (panel) untrack(blurEditor) })
  // Leaving the app ends editing and saves.
  $effect(() => onAppState((active) => { if (!active) { blurEditor(); void flush() } }))

  function setMode(next: EditorMode) {
    if (next === mode) return
    if (next === 'read') blurEditor()
    swapping = true
    setTimeout(() => (swapping = false), 120)
    modes = { ...modes, [id]: next }
    writeJson('twozero.notes.modes', modes)
  }
  function toggleMode() {
    impact('light')
    blurEditor()
    setMode(mode === 'read' ? 'live' : 'read')
  }
  function openMenu() {
    impact('light')
    blurEditor()
    panel = 'menu'
  }

  // The title only appears in the header once the note's own H1 has scrolled
  // past it (the header is opaque, so a clipped title underneath looks broken).
  let body: HTMLDivElement | undefined = $state()
  // A table cell's row/column menu opens by long-press (no right-click on a phone).
  $effect(() => installTableCellLongPress())
  // Double-tap the text in reading view → edit (the pencil in the header does the same).
  // Only reading view: while editing a double tap is the system's select-a-word.
  $effect(() => {
    const node = body
    if (!node) return
    return installDoubleTap(node, { enabled: () => mode === 'read' && !panel, onDoubleTap: () => { impact('light'); setMode('live') } })
  })
  $effect(() => {
    const node = body
    if (!node) return
    const onScroll = (event: Event) => { scrolled = ((event.target as HTMLElement).scrollTop ?? 0) > 44 }
    node.addEventListener('scroll', onScroll, { capture: true, passive: true })
    return () => node.removeEventListener('scroll', onScroll, { capture: true })
  })
  const savePosition = (position: EditorPosition) => { positions[id] = position; writeJson('twozero.notes.positions', positions) }

  // Navigate first, save after: the screen moves the frame it was tapped in,
  // and the draft's queue finishes the write in the background (the editor
  // flushes again on unmount, and a failed save toasts), so waiting for the
  // SQLite round-trip before popping bought nothing but a late, stuttering pop.
  function back() { void flush(); nav.back() }
  function navigate(noteId: string, at?: number) {
    void flush()
    panel = null
    if (noteId === id) { if (at !== undefined) handle?.jump(at); return }
    nav.openNote(noteId, at)
  }
  async function remove() {
    panel = null
    notify('warning')
    if (!(await confirmDestructive('delete this note?', 'it moves to trash; restore it from the notes list.', 'delete'))) return
    await flush()
    await deleteNote.run(id).catch(() => {})
    nav.back()
  }
  function exportPdf() {
    panel = null
    const current = note
    if (!current) return
    void flush().then(() => exportNotePdf({ ...current, content: handle?.view.state.doc.toString() ?? current.content }, all))
  }

  // ── attachments: the system photo picker or Files ──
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
      try { imported.push(attachmentMarkdown(await uploadFile.run(file))) } catch (error) { failed.push(file.name + (error instanceof Error ? ` (${error.message})` : '')) }
    }
    if (target && target.view.dom.isConnected && imported.length) target.insert('\n' + imported.join('\n\n') + '\n')
    if (failed.length) { error = 'could not import: ' + failed.join(', ') + '. retry to select these files again.'; retryAttachment = kind }
    attaching = false
  }
  const picked = (kind: 'photo' | 'file') => (event: Event & { currentTarget: HTMLInputElement }) => {
    const input = event.currentTarget
    const files = Array.from(input.files ?? [])
    input.value = ''
    void importFiles(kind, files)
  }
</script>

<input bind:this={photoInput} type="file" aria-label="choose photos or videos" accept={MEDIA_ACCEPT} multiple hidden onchange={picked('photo')} />
<input bind:this={fileInput} type="file" aria-label="choose files" accept={ATTACHMENT_ACCEPT} multiple hidden onchange={picked('file')} />

{#if notes.isLoading}
  <div class="mobile-screen mobile-safe-top mobile-note">
    <header class="mobile-header is-sticky"><span class="mobile-text-button">notes</span></header>
    <div class="mobile-skeleton" aria-label="opening note…" role="status">
      <span class="mobile-skeleton-line is-title"></span>
      {#each [70, 95, 88, 60, 92, 45] as width, i (i)}<span class="mobile-skeleton-line" style="width: {width}%"></span>{/each}
    </div>
  </div>
{:else if !note}
  <div class="mobile-screen mobile-center mobile-safe-top">
    <p>this note is in trash or is unavailable.</p>
    <button type="button" class="mobile-text-button" onclick={() => nav.back()}>back to notes</button>
  </div>
{:else}
  <div class="mobile-screen mobile-note mobile-safe-top">
    <!-- onpointerdown is swallowed so a tap while the keyboard is up activates
         the button instead of only dismissing the keyboard (the handlers blur). -->
    <header class="mobile-header is-sticky">
      <button type="button" class="mobile-text-button" aria-label="back to notes" onpointerdown={(e) => e.preventDefault()} onclick={back}><ChevronLeft size={20} />notes</button>
      {#if scrolled}
        <span class="mobile-header-title" transition:fade={{ duration: 160 }}>{note.title}</span>
      {:else}
        <span class="mobile-grow"></span>
      {/if}
      {#if editing}
        <button type="button" class="mobile-text-button" aria-label="dismiss keyboard" onpointerdown={(e) => e.preventDefault()} onclick={blurEditor}>done</button>
      {:else}
        <button type="button" class="mobile-icon" aria-label={mode === 'read' ? 'edit note' : 'reading view'} onpointerdown={(e) => e.preventDefault()} onclick={toggleMode}>
          {#if mode === 'read'}<Pencil size={20} />{:else}<BookOpen size={20} />{/if}
        </button>
      {/if}
      <button type="button" class="mobile-icon" aria-label="note actions" onpointerdown={(e) => e.preventDefault()} onclick={openMenu}><Ellipsis size={21} /></button>
    </header>
    {#if error}<p role="alert" class="mobile-error">{error}</p>{/if}
    {#if retryAttachment}<button type="button" class="mobile-text-button" onclick={() => attach(retryAttachment!)}>retry attachment</button>{/if}
    {#if attaching}<p role="progressbar" class="mobile-muted mobile-padded">importing attachments…</p>{/if}
    <div bind:this={body} class="mobile-note-body" class:is-swapping={swapping}>
      <NoteEditor
        noteId={id}
        initialContent={note.content}
        {mode}
        folding={false}
        onModeChange={(next) => setMode(next === 'read' ? 'read' : 'live')}
        position={positions[id]}
        onPosition={savePosition}
        onNavigateToNote={navigate}
        onEditingChange={(value) => (editing = value)}
        onReady={(h, save) => {
          handle = h
          flush = save
          if (offset !== undefined && Number.isFinite(offset)) h.jump(offset)
          // A new note opens ready to type, with the caret after the title line.
          else if (focusBody) h.jump(bodyStart(h.view.state.doc.toString()))
        }}
      />
    </div>
    {#if editing}
      <FormattingBar oncommand={(name) => handle?.command(name)} onattach={() => (panel = 'attach')} ondismiss={blurEditor} />
    {/if}
  </div>

  {#if panel === 'menu'}
    <Sheet title="note actions" onclose={() => (panel = null)}>
      <button type="button" class="mobile-row" onclick={() => { panel = null; handle?.command('find') }}>find in note</button>
      <!-- A greyed-out row says why it is greyed out; a bare one reads as broken. -->
      <button type="button" class="mobile-row" disabled={mode === 'read' || attaching} onclick={() => (panel = 'attach')}>
        attach photo, video or file{#if mode === 'read'}<small>switch to editing first</small>{/if}
      </button>
      <button type="button" class="mobile-row" onclick={() => { impact('light'); updateNote.mutate(id, { is_bookmarked: !note.isBookmarked }); panel = null }}>{note.isBookmarked ? 'remove bookmark' : 'bookmark'}</button>
      <button type="button" class="mobile-row" onclick={() => { impact('light'); updateNote.mutate(id, { is_public: !note.isPublic }); panel = null }}>{note.isPublic ? 'make private' : 'make public'}</button>
      <button type="button" class="mobile-row" disabled={!note.isPublic} onclick={() => { panel = null; void openNoteLink(note) }}>
        open in browser{#if !note.isPublic}<small>make the note public first</small>{/if}
      </button>
      <button type="button" class="mobile-row" onclick={exportPdf}>export pdf</button>
      <button type="button" class="mobile-row is-destructive" onclick={() => void remove()}>delete</button>
    </Sheet>
  {:else if panel === 'attach'}
    <Sheet title="attach" onclose={() => (panel = null)}>
      <button type="button" class="mobile-row" disabled={attaching} onclick={() => attach('photo')}>photo or video</button>
      <button type="button" class="mobile-row" disabled={attaching} onclick={() => attach('file')}>file</button>
    </Sheet>
  {/if}
{/if}
