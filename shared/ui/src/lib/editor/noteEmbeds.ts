import { StateField, type EditorState } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { createEditor, getMode, mathExtension, tableExtension } from 'strata-editor'
import { embeddedContent, parseNote, type NoteIndex } from '@notes-engine/knowledge'

class NoteEmbed extends WidgetType {
  private view?: EditorView
  constructor(readonly index: NoteIndex, readonly sourceId: string, readonly target: string, readonly open: (id: string, offset?: number) => void, readonly trail: string[]) { super() }
  toDOM() {
    const root = document.createElement('section')
    root.className = 'notes-transclusion'
    const result = embeddedContent(this.index, this.sourceId, this.target)
    if (!result.note || this.trail.includes(result.note.id) || this.trail.length >= 4) {
      root.textContent = result.note ? 'circular note embed: ' + result.note.title : result.content
      return root
    }
    const header = document.createElement('button'); header.className = 'notes-transclusion-title'; header.textContent = result.note.title
    header.onclick = () => this.open(result.note!.id)
    root.append(header)
    const content = document.createElement('div'); root.append(content)
    this.view = createEditor(content, {
      doc: result.content, mode: 'read', readOnly: true,
      extensions: [mathExtension(), tableExtension(), noteEmbedExtension(() => this.index, () => result.note!.id, this.open, [...this.trail, result.note.id])],
    })
    return root
  }
  destroy() { this.view?.destroy() }
  eq(other: NoteEmbed) { return this.target === other.target && this.index === other.index }
  ignoreEvent() { return true }
}
export function noteEmbedExtension(getIndex: () => NoteIndex, source: () => string, open: (id: string, offset?: number) => void, trail: string[] = []) {
  function build(state: EditorState) {
    if (getMode(state) === 'source') return Decoration.none
    const decorations = parseNote(state.doc.toString()).references.filter(ref => ref.embed && !ref.target.startsWith('file:')).flatMap(ref => {
      const line = state.doc.lineAt(ref.from)
      // Block widgets require a whole line. Inline embeds retain readable source.
      if (state.sliceDoc(line.from, ref.from).trim() || state.sliceDoc(ref.to, line.to).trim()) return []
      const widget = new NoteEmbed(getIndex(), source(), ref.target, open, trail.length ? trail : [source()])
      const active = getMode(state) === 'live' && state.selection.main.head >= line.from && state.selection.main.head <= line.to
      return active ? [Decoration.widget({ widget, block: true, side: 1 }).range(line.to)] : [Decoration.replace({ widget, block: true }).range(line.from, line.to)]
    })
    return Decoration.set(decorations, true)
  }
  return StateField.define({ create: build, update: (_value, transaction) => build(transaction.state), provide: field => EditorView.decorations.from(field) })
}
