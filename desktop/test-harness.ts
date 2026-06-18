import React from 'react'
import { createRoot } from 'react-dom/client'
import { MarkdownEditor } from 'strata-editor'
import { Decoration, ViewPlugin, WidgetType } from '@codemirror/view'
import type { EditorView, DecorationSet } from '@codemirror/view'
import { RangeSetBuilder } from '@codemirror/state'
import { syntaxTree } from '@codemirror/language'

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
  if (fenceCountAbove % 2 === 1) return

  if (line.number < state.doc.lines) {
    const nextLine = state.doc.line(line.number + 1)
    if (nextLine.text.trim() === '```') return
  }

  view.dispatch({
    changes: { from: pos, insert: '\n\n```' },
    selection: { anchor: pos + 1 },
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

const extensions = [codeLanguageBadgeExtension()]

function App() {
  const ref = React.useRef<{ getEditorView: () => unknown }>(null)
  const onChange = React.useCallback((v: string) => {
    ;(window as any).__lastValue = v
    console.log('CONTENT:', JSON.stringify(v))
    const view = ref.current?.getEditorView() as EditorView | undefined
    if (view) maybeAutoCloseFence(view)
  }, [])
  return React.createElement(MarkdownEditor, {
    ref,
    defaultValue: '',
    extensions,
    onChange,
  })
}

const root = createRoot(document.getElementById('root')!)
root.render(React.createElement(App))
