import { Decoration, EditorView, WidgetType } from '@codemirror/view'

class InlineTitle extends WidgetType {
  constructor(readonly title: string, readonly rename: (title: string) => void) { super() }
  eq(other: InlineTitle) { return this.title === other.title }
  get estimatedHeight() { return 57 }
  toDOM() {
    const element = document.createElement('div')
    element.className = 'notes-inline-title'
    const input = document.createElement('input')
    input.className = 'knowledge-note-title'
    input.setAttribute('aria-label', 'Note title')
    input.placeholder = 'Note title'
    input.value = this.title.split('/').at(-1) ?? this.title
    input.addEventListener('blur', () => this.rename(input.value))
    input.addEventListener('keydown', event => { if (event.key === 'Enter') { event.preventDefault(); input.blur() } })
    element.append(input)
    return element
  }
  updateDOM(element: HTMLElement) {
    const input = element.querySelector('input')!
    if (document.activeElement !== input) input.value = this.title.split('/').at(-1) ?? this.title
    return true
  }
  ignoreEvent() { return true }
}

/** Independent title inside the document scroller; never part of Markdown. */
export const inlineTitle = (title: string, rename: (title: string) => void) => EditorView.decorations.of(Decoration.set([
  Decoration.widget({ widget: new InlineTitle(title, rename), block: true, side: -1 }).range(0),
]))
