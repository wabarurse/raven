import { useCallback, useEffect, useMemo, useRef } from 'react'
import { MarkdownEditor, EditorErrorBoundary, createThemeStyles } from 'strata-editor'
import type { MarkdownEditorHandle } from 'strata-editor'
import { closeBrackets, closeBracketsKeymap } from '@codemirror/autocomplete'
import { selectAll } from '@codemirror/commands'
import { search, searchKeymap } from '@codemirror/search'
import { Decoration, keymap, WidgetType, ViewPlugin, EditorView } from '@codemirror/view'
import type { DecorationSet, KeyBinding } from '@codemirror/view'
import { RangeSetBuilder } from '@codemirror/state'
import type { Extension } from '@codemirror/state'
import { syntaxTree } from '@codemirror/language'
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
import { markdownLinkExtension } from './linkExtension'
import { appLinkExtension, type LinearIssue } from './appLinks'
import { apiFetch } from './apiFetch'
import { formattingCommands } from './formattingCommands'

// Registered ahead of defaultKeymap: Mod-i otherwise selects parent syntax.
export const formattingKeymap: KeyBinding[] = [
  { key: 'Mod-b', run: formattingCommands.bold },
  { key: 'Mod-i', run: formattingCommands.italic },
  { key: 'Mod-k', run: formattingCommands.link },
  { key: 'Mod-Shift-h', run: formattingCommands.highlight },
  { key: 'Mod-/', run: formattingCommands.comment },
]

// strata already binds Mod-a inside the editor. The desktop can also route
// select-all here when the note is open but focus is on non-editable app chrome.
export const noteSelectAllKeymap: KeyBinding[] = [
  { key: 'Mod-a', run: selectAll, scope: 'note' },
]

export function exitCodeBlock(view: EditorView): boolean {
  if (view.state.readOnly) return false
  const pos = view.state.selection.main.head
  let inside = false
  for (let node = syntaxTree(view.state).resolveInner(pos, -1); node; node = node.parent!) if (node.name === 'FencedCode') inside = true
  if (!inside) return false
  const text = view.state.doc.toString()
  const afterCursor = text.slice(pos)
  const match = afterCursor.match(/[\s\S]*?\n```[ \t]*(\n|$)/)
  if (!match) return false
  const end = pos + match[0].length
  const needsLine = end === text.length && !text.endsWith('\n')
  view.dispatch({
    changes: needsLine ? { from: end, insert: '\n' } : undefined,
    selection: { anchor: end + (needsLine ? 1 : 0) },
    scrollIntoView: true,
  })
  return true
}

export function maybeAutoCloseFence(view: EditorView): void {
  const { state } = view
  const sel = state.selection.main
  if (!sel.empty) return

  const pos = sel.head
  const line = state.doc.lineAt(pos)
  const before = line.text.slice(0, pos - line.from)
  const after = line.text.slice(pos - line.from)
  if (!/^\s*```$/.test(before) || after.trim() !== '') return

  let fenceCountAbove = 0
  for (let i = 1; i < line.number; i++) {
    if (/^\s*```/.test(state.doc.line(i).text)) fenceCountAbove++
  }
  if (fenceCountAbove % 2 === 1) return

  if (line.number < state.doc.lines) {
    const nextLine = state.doc.line(line.number + 1)
    if (nextLine.text.trim() === '```') return
  }

  view.dispatch({
    changes: { from: pos, insert: '\n```' },
    selection: { anchor: pos },
    scrollIntoView: true,
  })
}

class LangBadgeWidget extends WidgetType {
  constructor(readonly lang: string) {
    super()
  }

  toDOM(): HTMLElement {
    const span = document.createElement('span')
    span.className = 'cm-lang-badge'
    span.textContent = this.lang
    return span
  }

  ignoreEvent(): boolean {
    return true
  }

  eq(other: LangBadgeWidget): boolean {
    return other.lang === this.lang
  }
}

function buildLangBadgeDecorations(view: EditorView): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>()
  const { state } = view
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== 'FencedCode') return
      const infoNode = node.node.getChild('CodeInfo')
      if (!infoNode) return
      const lang = state.sliceDoc(infoNode.from, infoNode.to).trim()
      if (!lang) return
      const firstLine = state.doc.lineAt(node.from)
      builder.add(firstLine.from, firstLine.from, Decoration.line({ class: 'cm-fence-line' }))
      builder.add(
        firstLine.to,
        firstLine.to,
        Decoration.widget({ widget: new LangBadgeWidget(lang), side: 1 }),
      )
    },
  })
  return builder.finish()
}

export function codeLanguageBadgeExtension() {
  return ViewPlugin.fromClass(
    class {
      decorations: DecorationSet
      constructor(view: EditorView) {
        this.decorations = buildLangBadgeDecorations(view)
      }
      update(update: { docChanged: boolean; viewportChanged: boolean; view: EditorView }): void {
        if (update.docChanged || update.viewportChanged) {
          this.decorations = buildLangBadgeDecorations(update.view)
        }
      }
    },
    { decorations: (v) => v.decorations },
  )
}

// --- Task-list checkboxes ----------------------------------------------------
// Renders GFM task markers (`[ ]` / `[x]`) as interactive checkboxes without
// otherwise touching the raw-markdown editing experience. Clicking a checkbox
// toggles the marker text. The rest of the line stays plain markdown.

class TaskCheckboxWidget extends WidgetType {
  constructor(
    readonly checked: boolean,
    readonly from: number,
    readonly to: number,
  ) {
    super()
  }

  toDOM(): HTMLElement {
    const box = document.createElement('input')
    box.type = 'checkbox'
    box.checked = this.checked
    box.className = 'cm-task-checkbox'
    box.setAttribute('aria-label', this.checked ? 'Completed task' : 'Incomplete task')
    box.dataset.taskFrom = String(this.from)
    box.dataset.taskTo = String(this.to)
    box.dataset.taskChecked = String(this.checked)
    return box
  }

  eq(other: TaskCheckboxWidget): boolean {
    return other.checked === this.checked && other.from === this.from && other.to === this.to
  }

  ignoreEvent(): boolean {
    return false
  }
}

function buildTaskCheckboxDecorations(view: EditorView): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>()
  const { state } = view
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== 'TaskMarker') return
      const text = state.sliceDoc(node.from, node.to)
      const checked = /[xX]/.test(text)
      builder.add(
        node.from,
        node.to,
        Decoration.replace({ widget: new TaskCheckboxWidget(checked, node.from, node.to) }),
      )
    },
  })
  return builder.finish()
}

const taskCheckboxClickHandler = EditorView.domEventHandlers({
  mousedown(event, view) {
    const target = event.target as HTMLElement
    if (
      !target.classList.contains('cm-task-checkbox') ||
      !target.dataset.taskFrom ||
      !target.dataset.taskTo
    ) {
      return false
    }
    const from = parseInt(target.dataset.taskFrom, 10)
    const to = parseInt(target.dataset.taskTo, 10)
    const wasChecked = target.dataset.taskChecked === 'true'
    event.preventDefault()
    event.stopPropagation()
    view.dispatch({ changes: { from, to, insert: wasChecked ? '[ ]' : '[x]' } })
    return true
  },
})

export function taskCheckboxExtension() {
  return [
    ViewPlugin.fromClass(
      class {
        decorations: DecorationSet
        constructor(view: EditorView) {
          this.decorations = buildTaskCheckboxDecorations(view)
        }
        update(update: { docChanged: boolean; viewportChanged: boolean; view: EditorView }): void {
          if (update.docChanged || update.viewportChanged) {
            this.decorations = buildTaskCheckboxDecorations(update.view)
          }
        }
      },
      {
        decorations: (v) => v.decorations,
        // Skip the cursor across the checkbox so arrow keys don't land mid-marker.
        provide: (plugin) =>
          EditorView.atomicRanges.of((view) => view.plugin(plugin)?.decorations ?? Decoration.none),
      },
    ),
    taskCheckboxClickHandler,
  ]
}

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
