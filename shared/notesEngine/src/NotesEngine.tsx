import { useCallback, useEffect, useMemo, useRef } from 'react'
import { MarkdownEditor, EditorErrorBoundary, createThemeStyles } from 'strata-editor'
import type { MarkdownEditorHandle } from 'strata-editor'
import { closeBrackets, closeBracketsKeymap } from '@codemirror/autocomplete'
import { search, searchKeymap } from '@codemirror/search'
import { keymap, EditorView } from '@codemirror/view'
import type { Extension } from '@codemirror/state'
import { tableExtension, calloutExtension, mathExtension, imageEmbedExtension } from 'strata-editor'
import { useUpdateNote } from './hooks/useNotes'
import { useUploadFile } from './hooks/useFiles'
import { useEngineBaseUrl } from './context'
import { DEBOUNCE_MS } from './constants'
import { fileEmbedExtension } from './fileEmbedExtension'
import { fileEmbedPreviewExtension } from './fileEmbedPreviewExtension'
import { simpleSearchPanel } from './simpleSearchPanel'
import { taskListKeymap } from './taskListShortcut'
import { listIndentKeymap } from './listIndentExtension'
import { listHangingIndent } from './listHangingIndent'
import { alternatingBullets } from './listBulletStyle'
import { markdownLinkExtension } from './linkExtension'
import { appLinkExtension, type LinearIssue } from './appLinks'
import { apiFetch } from './apiFetch'

export {
  formattingKeymap,
  noteSelectAllKeymap,
  exitCodeBlock,
  maybeAutoCloseFence,
  codeLanguageBadgeExtension,
  taskCheckboxExtension,
} from './editorExtensions'
import { maybeAutoCloseFence, codeLanguageBadgeExtension, taskCheckboxExtension, noteSelectAllKeymap, exitCodeBlock } from './editorExtensions'

export type NotesEngineProps = {
  noteId: string
  initialContent: string
  extensions?: Extension
}

function NotesEngineInner({ noteId, initialContent, extensions }: NotesEngineProps) {
  const { mutate: updateNote } = useUpdateNote()
  const { mutateAsync: uploadFile } = useUploadFile()
  const base = useEngineBaseUrl()
  const editorRef = useRef<MarkdownEditorHandle>(null)

  const activeNoteIdRef = useRef(noteId)
  const pendingTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const pendingContentRef = useRef<string | null>(null)
  const valueRef = useRef(initialContent)

  const flushSave = useCallback(() => {
    if (pendingTimerRef.current !== null) {
      clearTimeout(pendingTimerRef.current)
      pendingTimerRef.current = null
    }
    if (pendingContentRef.current !== null) {
      updateNote({ id: activeNoteIdRef.current, body: { content: pendingContentRef.current } })
      pendingContentRef.current = null
    }
  }, [updateNote])

  useEffect(() => {
    if (activeNoteIdRef.current !== noteId) {
      flushSave()
      activeNoteIdRef.current = noteId
    }
  }, [noteId, flushSave])

  useEffect(() => {
    return () => flushSave()
  }, [flushSave])

  const handleChange = useCallback(
    (content: string) => {
      valueRef.current = content
      pendingContentRef.current = content
      if (pendingTimerRef.current !== null) clearTimeout(pendingTimerRef.current)
      pendingTimerRef.current = setTimeout(() => {
        pendingTimerRef.current = null
        if (pendingContentRef.current !== null) {
          updateNote({
            id: activeNoteIdRef.current,
            body: { content: pendingContentRef.current },
          })
          pendingContentRef.current = null
        }
      }, DEBOUNCE_MS)

      const view = editorRef.current?.getEditorView() as EditorView | undefined
      if (view) maybeAutoCloseFence(view)
    },
    [updateNote],
  )

  const themeStyles = useMemo(
    () =>
      ({
        ...createThemeStyles({ mode: 'dark' }),
        '--editor-bg': 'transparent',
        '--editor-gutter-bg': 'transparent',
        '--editor-line-highlight': 'rgba(255,255,255,0.025)',
      }) as React.CSSProperties,
    [],
  )

  const editorExtensions = useMemo(
    () => [
      closeBrackets(),
      tableExtension(),
      calloutExtension(),
      mathExtension(),
      imageEmbedExtension(),
      fileEmbedPreviewExtension(base),
      codeLanguageBadgeExtension(),
      taskCheckboxExtension(),
      // WAB-231: a pasted app URL becomes `[label](url)` (one registry, `appLinks.ts`);
      // WAB-217: Linear links are resolved through the connected Linear accounts.
      appLinkExtension({
        resolve: (ref) =>
          apiFetch<LinearIssue>(
            base,
            `/api/connections/linear/issues/${encodeURIComponent(ref.identifier)}?workspace=${encodeURIComponent(ref.workspace)}`,
          ),
      }),
      // WAB-193: `[text](url)` renders as clickable text; click opens the system browser.
      markdownLinkExtension(),
      extensions ?? [],
      // WAB-44: Tab nests a bullet / inserts indent, Shift-Tab un-nests.
      listIndentKeymap(),
      // WAB-229: a wrapped bullet continues under its text, not under the marker.
      listHangingIndent(),
      // Bullets alternate solid / hollow with nesting depth.
      alternatingBullets(),
      search({ top: true, createPanel: simpleSearchPanel }),
      keymap.of([
        ...closeBracketsKeymap,
        ...searchKeymap,
        ...noteSelectAllKeymap,
        // WAB-122: Cmd/Ctrl+L inserts / toggles a `- [ ]` task checkbox.
        ...taskListKeymap,
        { key: 'Escape', run: exitCodeBlock },
        { key: 'Mod-Enter', run: exitCodeBlock },
      ]),
      fileEmbedExtension({
        upload: (file) =>
          uploadFile(file).then((f) => ({
            name: f.name,
            mimeType: f.mimeType,
            url: f.url,
            thumbnailUrl: f.thumbnailUrl,
          })),
      }),
    ],
    [base, uploadFile, extensions],
  )

  return (
    <div style={themeStyles} className="strata-editor-root">
      <EditorErrorBoundary>
        <MarkdownEditor
          ref={editorRef}
          value={valueRef.current}
          onChange={handleChange}
          extensions={editorExtensions}
        />
      </EditorErrorBoundary>
    </div>
  )
}

export function NotesEngine(props: NotesEngineProps) {
  return <NotesEngineInner key={props.noteId} {...props} />
}
