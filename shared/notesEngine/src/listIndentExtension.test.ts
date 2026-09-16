import { describe, expect, it } from 'vitest'
import { EditorState, EditorSelection } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown } from '@codemirror/lang-markdown'
import { indentUnit } from '@codemirror/language'
import { indentListItemOrInsertTab, dedentListItem, listIndentKeymap, INDENT_UNIT } from './listIndentExtension'

// Run a StateCommand against a bare EditorState (no DOM needed) and return the
// resulting state, or null if the command declined.
function run(
  cmd: typeof indentListItemOrInsertTab,
  doc: string,
  anchor: number,
  head = anchor,
): { state: EditorState; handled: boolean } {
  let state = EditorState.create({
    doc,
    selection: EditorSelection.single(anchor, head),
    extensions: [markdown()],
  })
  const handled = cmd({
    state,
    dispatch: (tr) => {
      state = tr.state
    },
  })
  return { state, handled }
}

describe('WAB-44: Tab on a markdown list item', () => {
  it('indents a "- " bullet line by one indent unit and keeps the cursor on its text', () => {
    const doc = '- first\n- second'
    const cursor = doc.indexOf('second') + 3 // "- sec|ond"
    const { state, handled } = run(indentListItemOrInsertTab, doc, cursor)
    expect(handled).toBe(true)
    expect(state.doc.toString()).toBe('- first\n    - second')
    expect(state.sliceDoc(state.selection.main.head - 3, state.selection.main.head)).toBe('sec')
  })

  it('indents the whole line even when the cursor sits at the very start', () => {
    const { state } = run(indentListItemOrInsertTab, '- item', 0)
    expect(state.doc.toString()).toBe('    - item')
    expect(state.selection.main.head).toBe(4)
  })

  it.each([
    ['* star', '    * star'],
    ['+ plus', '    + plus'],
    ['1. ordered', '    1. ordered'],
    ['2) paren-ordered', '    2) paren-ordered'],
    ['- [ ] task', '    - [ ] task'],
    ['- [x] done task', '    - [x] done task'],
    ['    - already nested', '        - already nested'],
    ['-', '    -'],
  ])('treats %j as a list line', (input, expected) => {
    const { state } = run(indentListItemOrInsertTab, input, input.length)
    expect(state.doc.toString()).toBe(expected)
  })

  it('nests every line of a multi-line selection', () => {
    const doc = '- a\n- b\n- c'
    const { state } = run(indentListItemOrInsertTab, doc, 0, doc.length)
    expect(state.doc.toString()).toBe('    - a\n    - b\n    - c')
    expect(state.selection.main.from).toBe(4)
    expect(state.selection.main.to).toBe(state.doc.length)
  })

  it('inserts the indent unit at the cursor on a plain (non-list) line', () => {
    const doc = 'hello world'
    const { state, handled } = run(indentListItemOrInsertTab, doc, 5)
    expect(handled).toBe(true)
    expect(state.doc.toString()).toBe('hello     world')
    expect(state.selection.main.head).toBe(9)
  })

  it('does not mistake a horizontal rule or a negative number for a bullet', () => {
    expect(run(indentListItemOrInsertTab, '---', 3).state.doc.toString()).toBe('---    ')
    expect(run(indentListItemOrInsertTab, '-5 degrees', 0).state.doc.toString()).toBe(
      '    -5 degrees',
    )
  })
})

describe('WAB-44: Shift-Tab on a markdown list item', () => {
  it('removes one indent unit from a nested bullet', () => {
    const doc = '- a\n    - b'
    const { state, handled } = run(dedentListItem, doc, doc.length)
    expect(handled).toBe(true)
    expect(state.doc.toString()).toBe('- a\n- b')
    expect(state.selection.main.head).toBe(state.doc.length)
  })

  it('removes a single leading tab when the line is tab-indented', () => {
    const { state } = run(dedentListItem, '\t- b', 4)
    expect(state.doc.toString()).toBe('- b')
  })

  it('only removes as much as exists when the line is under-indented', () => {
    const { state } = run(dedentListItem, ' - b', 4)
    expect(state.doc.toString()).toBe('- b')
  })

  it('leaves a top-level bullet untouched but still claims the key', () => {
    const { state, handled } = run(dedentListItem, '- b', 3)
    expect(handled).toBe(true)
    expect(state.doc.toString()).toBe('- b')
  })

  it('dedents every line of a multi-line selection', () => {
    const doc = '    - a\n    - b'
    const { state } = run(dedentListItem, doc, 0, doc.length)
    expect(state.doc.toString()).toBe('- a\n- b')
  })
})

describe('WAB-44: keymap wiring in a real EditorView', () => {
  function mount(doc: string, cursor: number): EditorView {
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    return new EditorView({
      state: EditorState.create({
        doc,
        selection: EditorSelection.cursor(cursor),
        extensions: [markdown(), listIndentKeymap()],
      }),
      parent,
    })
  }

  function press(view: EditorView, key: string, shift = false): boolean {
    const event = new KeyboardEvent('keydown', {
      key,
      code: key,
      shiftKey: shift,
      bubbles: true,
      cancelable: true,
    })
    view.contentDOM.dispatchEvent(event)
    return event.defaultPrevented
  }

  it('Tab keydown nests the bullet and is consumed (focus cannot leave the editor)', () => {
    const view = mount('- item', 6)
    const prevented = press(view, 'Tab')
    expect(prevented).toBe(true)
    expect(view.state.doc.toString()).toBe('    - item')
    view.destroy()
  })

  it('Shift-Tab keydown un-nests the bullet and is consumed', () => {
    const view = mount('    - item', 10)
    const prevented = press(view, 'Tab', true)
    expect(prevented).toBe(true)
    expect(view.state.doc.toString()).toBe('- item')
    view.destroy()
  })
})

describe('WAB-227: a tab is four spaces', () => {
  it('exports a four-space indent unit', () => {
    expect(INDENT_UNIT).toBe('    ')
  })

  it('Tab on a plain line inserts exactly four spaces even on a bare state with the CodeMirror default unit', () => {
    const { state } = run(indentListItemOrInsertTab, 'abc', 0)
    expect(state.doc.toString()).toBe('    abc')
    expect(state.selection.main.head).toBe(4)
  })

  it('Tab nests a bullet by four spaces and Shift-Tab removes exactly four', () => {
    const nested = run(indentListItemOrInsertTab, '- item', 6).state
    expect(nested.doc.toString()).toBe('    - item')
    const back = run(dedentListItem, nested.doc.toString(), 10).state
    expect(back.doc.toString()).toBe('- item')
  })

  it('Shift-Tab on a two-space (legacy) indent removes only what is there', () => {
    const { state } = run(dedentListItem, '  - item', 8)
    expect(state.doc.toString()).toBe('- item')
  })

  it('Shift-Tab on an eight-space indent removes one four-space level', () => {
    const { state } = run(dedentListItem, '        - item', 14)
    expect(state.doc.toString()).toBe('    - item')
  })

  it('listIndentKeymap() also configures the editor indent unit to four spaces', () => {
    const state = EditorState.create({ doc: '', extensions: [markdown(), listIndentKeymap()] })
    expect(state.facet(indentUnit)).toBe('    ')
  })

  it('Tab keydown in a real EditorView with the default unit still produces four spaces', () => {
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    const view = new EditorView({
      state: EditorState.create({
        doc: 'text',
        selection: EditorSelection.cursor(0),
        extensions: [markdown(), listIndentKeymap()],
      }),
      parent,
    })
    const event = new KeyboardEvent('keydown', { key: 'Tab', code: 'Tab', bubbles: true, cancelable: true })
    view.contentDOM.dispatchEvent(event)
    expect(event.defaultPrevented).toBe(true)
    expect(view.state.doc.toString()).toBe('    text')
    view.destroy()
  })
})
