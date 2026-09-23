<script lang="ts">
  // One mounted note: its draft/save queue, the attachment + app-link
  // extensions, rename and cross-entity navigation (port of v1's
  // components/NotesEngine.tsx). The parent keys it by note id.
  import { onDestroy } from 'svelte'
  import type { EditorMode } from 'strata-editor'
  import { fileEmbedExtension } from '@notes-engine/fileEmbedExtension'
  import { refineHighlight } from '@notes-engine/refineHighlight'
  import { appLinkExtension } from '@notes-engine/appLinks'
  import type { EntityType } from '@notes-engine/types'
  import { resolveLinearIssue } from '@v1/lib/linearIssues'
  import { attachmentPreviewExtension } from '@v1/components/attachments/preview'
  import { app } from '../../lib/appState.svelte'
  import { apiBaseUrl } from '../../lib/config'
  import { createNote, updateNote, uploadFile, useFiles, useNotes } from '../../lib/data.svelte'
  import type { EditorPosition, EditorSurfaceHandle } from '../../lib/editor/surface'
  import { NoteDraft } from '../../lib/noteDraft.svelte'
  import EditorSurface from './EditorSurface.svelte'

  let {
    noteId,
    initialContent,
    onNavigateToNote,
    mode = 'live',
    onModeChange = () => {},
    theme = 'dark',
    onReady,
    position,
    onPosition,
    toolbar = false,
    onEditingChange,
    onQuickSwitch,
    folding = true,
  }: {
    noteId: string
    initialContent: string
    onNavigateToNote: (id: string, offset?: number) => void
    mode?: EditorMode
    onModeChange?: (mode: EditorMode) => void
    theme?: 'dark' | 'light'
    onReady?: (handle: EditorSurfaceHandle, flush: () => Promise<void>) => void
    position?: EditorPosition
    onPosition?: (position: EditorPosition) => void
    toolbar?: boolean
    /** Focus entered/left the editor (mobile shows its formatting bar while editing). */
    onEditingChange?: (editing: boolean) => void
    /** ⌘O inside the editor; the parent shows its quick switcher. */
    onQuickSwitch?: () => void
    /** Heading/list folding with its gutter chevrons. */
    folding?: boolean
  } = $props()

  const notes = useNotes()
  const files = useFiles()
  // The parent re-keys this component per note, so the initial props are the note's for good.
  // svelte-ignore state_referenced_locally
  const draft = new NoteDraft(noteId, initialContent)
  let renameError = $state('')

  // A newer stored copy (sync, a rename rewriting links) flows in unless unsaved text is pending.
  $effect(() => draft.receive(initialContent))
  onDestroy(() => draft.dispose())

  const base = apiBaseUrl()
  const extensions = $derived([
    // WAB-248: the span a refine is working on shimmers in place.
    refineHighlight(),
    ...(mode === 'source' ? [] : [attachmentPreviewExtension(base, files.data ?? [])]),
    fileEmbedExtension({ upload: (file) => uploadFile.run(file) }),
    // WAB-231: a pasted app URL becomes `[label](url)`; Linear links pick up their title (WAB-217).
    appLinkExtension({ resolve: (ref) => resolveLinearIssue(base, ref) }),
  ])

  $effect(() => {
    const flush = () => { void draft.flush() }
    const visibility = () => { if (document.visibilityState === 'hidden') flush() }
    window.addEventListener('blur', flush)
    window.addEventListener('beforeunload', flush)
    document.addEventListener('visibilitychange', visibility)
    return () => {
      window.removeEventListener('blur', flush)
      window.removeEventListener('beforeunload', flush)
      document.removeEventListener('visibilitychange', visibility)
    }
  })

  const title = $derived((notes.data ?? []).find((note) => note.id === noteId)?.title)

  function rename(next: string) {
    const current = (notes.data ?? []).find((note) => note.id === noteId)
    if (!current) return
    const full = (current.title.includes('/') ? current.title.slice(0, current.title.lastIndexOf('/') + 1) : '') + next
    if (full === current.title) return
    void draft.flush()
      .then(() => updateNote.run(noteId, { title: full }))
      .then(() => (renameError = ''))
      .catch(() => (renameError = 'Could not rename this note. Please retry.'))
  }
</script>

{#if renameError}<p role="alert" class="px-4 py-2 text-sm text-red-300">{renameError}</p>{/if}
{#if draft.error}<button type="button" class="px-4 py-2 text-sm text-red-300" onclick={() => void draft.flush()}>{draft.error}</button>{/if}
<EditorSurface
  {noteId}
  content={draft.content}
  notes={notes.data ?? []}
  files={files.data ?? []}
  onChange={draft.change}
  {title}
  onRename={rename}
  {mode}
  {onModeChange}
  {theme}
  {toolbar}
  {extensions}
  onNavigate={onNavigateToNote}
  onEntityNavigate={(type, id) => { void draft.flush(); app.openEntity(type as EntityType, id) }}
  onCreate={(t) => createNote.run({ title: t })}
  {position}
  {onPosition}
  {onEditingChange}
  {onQuickSwitch}
  {folding}
  onReady={(handle) => onReady?.(handle, draft.flush)}
/>
