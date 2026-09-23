import { useEffect, useMemo, useRef, useState } from 'react'
import type { EditorMode } from 'strata-editor'
import { useNoteDraft, useEngineBaseUrl, useUploadFile, useFiles } from '@notes-engine'
import { fileEmbedExtension } from '@notes-engine/fileEmbedExtension'
import { refineHighlight } from '@notes-engine/refineHighlight'
import { appLinkExtension } from '@notes-engine/appLinks'
import { resolveLinearIssue } from '../lib/linearIssues'
import { attachmentPreviewExtension } from './attachments/preview'
import { useNotes, useCreateNote, useUpdateNote } from '../hooks/useNotes'
import { useAppState } from '../lib/appState'
import type { EntityType } from '../lib/api/types'
import { EditorSurface, type EditorSurfaceHandle, type EditorPosition } from './notes/EditorSurface'

export type NotesEngineProps = {
  noteId: string; initialContent: string; onNavigateToNote: (id: string, offset?: number) => void
  mode?: EditorMode; onModeChange?: (mode: EditorMode) => void; theme?: 'dark' | 'light'
  onReady?: (handle: EditorSurfaceHandle, flush: () => Promise<void>) => void
  position?: EditorPosition; onPosition?: (position: EditorPosition) => void
  toolbar?: boolean
}

function NoteEditor(props: NotesEngineProps) {
  const { openEntity } = useAppState()
  const { data: notes = [] } = useNotes()
  const { data: files = [] } = useFiles()
  const create = useCreateNote()
  const update = useUpdateNote()
  const [renameError, setRenameError] = useState('')
  const draft = useNoteDraft(props.noteId, props.initialContent)
  const base = useEngineBaseUrl()
  const upload = useUploadFile()
  const latest = useRef(upload.mutateAsync); latest.current = upload.mutateAsync
  const mode = props.mode ?? 'live'
  const extensions = useMemo(() => [
    // WAB-248: the span a refine is working on shimmers in place.
    refineHighlight(),
    ...(mode === 'source' ? [] : [attachmentPreviewExtension(base, files)]),
    fileEmbedExtension({ upload: file => latest.current(file) }),
    // WAB-231: a pasted app URL becomes `[label](url)` (`appLinks.ts` registry); Linear links pick up their title (WAB-217).
    appLinkExtension({ resolve: ref => resolveLinearIssue(base, ref) }),
  ], [base, mode, files])
  useEffect(() => {
    const flush = () => { void draft.flush() }
    const visibility = () => { if (document.visibilityState === 'hidden') flush() }
    window.addEventListener('blur', flush); window.addEventListener('beforeunload', flush)
    document.addEventListener('visibilitychange', visibility)
    return () => { window.removeEventListener('blur', flush); window.removeEventListener('beforeunload', flush); document.removeEventListener('visibilitychange', visibility) }
  }, [draft.flush])
  return <>
    {renameError && <p role="alert" className="px-4 py-2 text-sm text-red-300">{renameError}</p>}
    {draft.error && <button className="px-4 py-2 text-sm text-red-300" onClick={() => void draft.flush()}>{draft.error}</button>}
    <EditorSurface noteId={props.noteId} content={draft.content} notes={notes} files={files} onChange={draft.change}
      title={notes.find(note => note.id === props.noteId)?.title}
      onRename={title => { const current = notes.find(note => note.id === props.noteId); if (!current) return; const next = (current.title.includes('/') ? current.title.slice(0, current.title.lastIndexOf('/') + 1) : '') + title; if (next !== current.title) void draft.flush().then(() => update.mutateAsync({ id: props.noteId, body: { title: next } })).then(() => setRenameError('')).catch(() => setRenameError('Could not rename this note. Please retry.')) }}
      mode={mode} onModeChange={props.onModeChange ?? (() => {})} theme={props.theme} toolbar={props.toolbar ?? false}
      extensions={extensions} onNavigate={props.onNavigateToNote} onEntityNavigate={(type, id) => { void draft.flush(); openEntity(type as EntityType, id) }}
      onCreate={title => create.mutateAsync({ title })}
      position={props.position} onPosition={props.onPosition}
      onReady={handle => props.onReady?.(handle, draft.flush)}
    />
  </>
}
export function NotesEngine(props: NotesEngineProps) { return <NoteEditor key={props.noteId} {...props} /> }
