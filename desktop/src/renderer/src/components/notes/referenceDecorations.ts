import { StateField, type EditorState, type Range } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { syntaxTree } from '@codemirror/language'
import { getMode } from 'strata-editor'
import { parseNote, resolveTarget, type NoteIndex, type Reference } from '@notes-engine/knowledge'

class InternalLink extends WidgetType {
  constructor(readonly reference: Reference, readonly label: string) { super() }
  toDOM() {
    const span = document.createElement('span'); span.className = 'cm-wikilink'
    span.dataset.wikilinkTarget = this.reference.target; span.dataset.noteTarget = this.reference.target
    if (this.reference.alias) span.dataset.wikilinkAlias = this.reference.alias
    span.textContent = this.reference.alias ?? this.label; span.title = this.reference.target
    span.tabIndex = 0; span.setAttribute('role', 'link'); return span
  }
  eq(other: InternalLink) { return this.reference.target === other.reference.target && this.reference.alias === other.reference.alias && this.label === other.label }
  ignoreEvent() { return false }
}
export function referenceDecorations(index: () => NoteIndex, source: () => string) {
  function build(state: EditorState) {
    if (getMode(state) === 'source') return Decoration.none
    const content = state.doc.toString()
    const ranges: Range<Decoration>[] = []
    for (const match of content.matchAll(/%%[\s\S]*?(?:%%|$)/g)) {
      const from = match.index!, to = from + match[0].length
      let code = false
      for (let node = syntaxTree(state).resolveInner(from, 1); node; node = node.parent!) if (/Code/.test(node.name)) code = true
      if (code) continue
      if (getMode(state) === 'live' && state.selection.ranges.some(r => r.from <= to && r.to >= from)) continue
      ranges.push(Decoration.replace({}).range(from, to))
    }
    for (const ref of parseNote(content).references) {
      if (ref.embed || (!ref.target.startsWith('#') && content.slice(ref.from, ref.from + 2) === '[[')) continue
      const active = getMode(state) === 'live' && state.doc.lineAt(state.selection.main.head).number === state.doc.lineAt(ref.from).number
      if (active) continue
      const resolved = resolveTarget(index(), source(), ref.target)
      ranges.push(Decoration.replace({ widget: new InternalLink(ref, resolved.note?.title ?? ref.target) }).range(ref.from, ref.to))
    }
    return Decoration.set(ranges, true)
  }
  return StateField.define({ create: build, update: (_previous, transaction) => build(transaction.state), provide: field => EditorView.decorations.from(field) })
}
