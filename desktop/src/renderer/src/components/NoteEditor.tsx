import { useCallback, useEffect, useMemo, useRef } from 'react'
import { MarkdownEditor, EditorErrorBoundary, createThemeStyles } from 'strata-editor'
import type { MarkdownEditorHandle } from 'strata-editor'
import { closeBrackets, closeBracketsKeymap } from '@codemirror/autocomplete'
import { Decoration, keymap, WidgetType, ViewPlugin } from '@codemirror/view'
import type { EditorView, DecorationSet } from '@codemirror/view'
import { RangeSetBuilder } from '@codemirror/state'
import { syntaxTree } from '@codemirror/language'
import { tableExtension, calloutExtension, mathExtension, imageEmbedExtension } from 'strata-editor'
import { useUpdateNote } from '../hooks/useNotes'

/** Jump past the next closing ``` fence — lets you exit a code block with Escape */
function exitCodeBlock(view: EditorView): boolean {
  const pos = view.state.selection.main.head
  const text = view.state.doc.toString()
  const afterCursor = text.slice(pos)
  const match = afterCursor.match(/[\s\S]*?\n```[ \t]*(\n|$)/)
  if (!match) return false
  view.dispatch({
    selection: { anchor: pos + match[0].length },
    scrollIntoView: true,
  })
  return true
}

/**
 * Obsidian-style fence auto-close: typing the 3rd backtick on an otherwise
 * empty line immediately inserts a closing ``` on the next line, cursor
 * staying on the opening line.
 */
function maybeAutoCloseFence(view: EditorView): void {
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
  if (fenceCountAbove % 2 === 1) return // this ``` is closing an already-open fence

  if (line.number < state.doc.lines) {
    const nextLine = state.doc.line(line.number + 1)
    if (nextLine.text.trim() === '```') return // already closed (e.g. our own prior dispatch)
  }

  view.dispatch({
    changes: { from: pos, insert: '\n```' },
    selection: { anchor: pos },
    scrollIntoView: true,
  })
}

/** Small badge showing the fence's language, since Strata hides the raw ```lang text once you click away */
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

function codeLanguageBadgeExtension() {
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

const editorExtensions = [
  closeBrackets(),
  tableExtension(),
  calloutExtension(),
  mathExtension(),
  imageEmbedExtension(),
  codeLanguageBadgeExtension(),
  keymap.of([
    ...closeBracketsKeymap,
    { key: 'Escape', run: exitCodeBlock },
    { key: 'Mod-Enter', run: exitCodeBlock },
  ]),
]

type Props = {
  noteId: string
  initialContent: string
}

const DEBOUNCE_MS = 600

function EditorInner({ noteId, initialContent }: Props) {
  const { mutate: updateNote } = useUpdateNote()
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

// Re-key on noteId so the editor fully remounts per note — avoids stale content
// and ensures the flush effect fires correctly on note switch.
export function NoteEditor({ noteId, initialContent }: Props) {
  return <EditorInner key={noteId} noteId={noteId} initialContent={initialContent} />
}
