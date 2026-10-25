// WAB-122 — Cmd/Ctrl+L inserts a GFM task checkbox (`- [ ] `) on the current
// line(s). Drives a real CodeMirror EditorView (jsdom) through the same keymap
// the notes editor registers, and checks the marker renders as the clickable
// checkbox widget from WAB-14.
import { afterEach, describe, expect, it } from 'vitest'
import { EditorState, EditorSelection } from '@codemirror/state'
import { EditorView, keymap } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { syntaxTree } from '@codemirror/language'
import { toggleTaskListItem, taskListKeymap } from './taskListShortcut'
import { taskCheckboxExtension } from './editorExtensions'

const views: EditorView[] = []
afterEach(() => {
  while (views.length) views.pop()!.destroy()
  document.body.innerHTML = ''
})

function mount(doc: string, cursor = doc.length): EditorView {
  const parent = document.createElement('div')
  document.body.appendChild(parent)
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc,
      selection: EditorSelection.cursor(cursor),
      extensions: [
        markdown({ base: markdownLanguage }),
        taskCheckboxExtension(),
        keymap.of(taskListKeymap),
      ],
    }),
  })
  views.push(view)
  return view
}

function pressModL(view: EditorView): void {
  const isMac = /Mac/.test(navigator.platform)
  view.contentDOM.dispatchEvent(
    new KeyboardEvent('keydown', {
      key: 'l',
      code: 'KeyL',
      metaKey: isMac,
      ctrlKey: !isMac,
      bubbles: true,
      cancelable: true,
    }),
  )
}

describe('toggleTaskListItem (Cmd/Ctrl+L)', () => {
  it('turns an empty line into an empty task item with the cursor after the marker', () => {
    const view = mount('')
    expect(toggleTaskListItem(view)).toBe(true)
    expect(view.state.doc.toString()).toBe('- [ ] ')
    expect(view.state.selection.main.head).toBe('- [ ] '.length)
  })

  it('prefixes a plain line of text', () => {
    const view = mount('buy milk', 3)
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [ ] buy milk')
    expect(view.state.selection.main.head).toBe('- [ ] '.length + 3)
  })

  it('keeps leading indentation', () => {
    const view = mount('  nested')
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('  - [ ] nested')
  })

  it('adds the marker after an existing bullet or ordered-list prefix', () => {
    const bullet = mount('- item')
    toggleTaskListItem(bullet)
    expect(bullet.state.doc.toString()).toBe('- [ ] item')

    const ordered = mount('1. item')
    toggleTaskListItem(ordered)
    expect(ordered.state.doc.toString()).toBe('1. [ ] item')
  })

  it('checks an unchecked task and unchecks a checked one', () => {
    const view = mount('- [ ] task')
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [x] task')
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [ ] task')
  })

  it('applies to every line of a multi-line selection, adding markers where missing', () => {
    const doc = 'one\n- [x] two\nthree'
    const view = mount(doc)
    view.dispatch({ selection: EditorSelection.range(0, doc.length) })
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [ ] one\n- [x] two\n- [ ] three')
  })

  it('checks all lines when every selected line is already a task', () => {
    const doc = '- [ ] a\n- [x] b'
    const view = mount(doc)
    view.dispatch({ selection: EditorSelection.range(0, doc.length) })
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [x] a\n- [x] b')
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [ ] a\n- [ ] b')
  })

  it('only affects the line under the cursor', () => {
    const view = mount('first\nsecond', 0)
    toggleTaskListItem(view)
    expect(view.state.doc.toString()).toBe('- [ ] first\nsecond')
  })

  it('is bound to Mod-l in the editor keymap', () => {
    const view = mount('hello')
    pressModL(view)
    expect(view.state.doc.toString()).toBe('- [ ] hello')
  })

  it('does not fire on a plain "l" keypress', () => {
    const view = mount('hello')
    view.contentDOM.dispatchEvent(new KeyboardEvent('keydown', { key: 'l', bubbles: true }))
    expect(view.state.doc.toString()).toBe('hello')
  })
})

describe('the inserted marker renders as a clickable checkbox', () => {
  it('parses as a TaskMarker and renders an unchecked .cm-task-checkbox', () => {
    const view = mount('')
    toggleTaskListItem(view)
    let markers = 0
    syntaxTree(view.state).iterate({
      enter(node) {
        if (node.name === 'TaskMarker') markers++
      },
    })
    expect(markers).toBe(1)
    const box = view.dom.querySelector<HTMLInputElement>('input.cm-task-checkbox')
    expect(box).not.toBeNull()
    expect(box!.checked).toBe(false)
  })

  it('clicking the checkbox checks it, clicking again unchecks it', () => {
    const view = mount('todo')
    toggleTaskListItem(view)
    const click = () =>
      view.dom
        .querySelector('input.cm-task-checkbox')!
        .dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))
    click()
    expect(view.state.doc.toString()).toBe('- [x] todo')
    expect(view.dom.querySelector<HTMLInputElement>('input.cm-task-checkbox')!.checked).toBe(true)
    click()
    expect(view.state.doc.toString()).toBe('- [ ] todo')
  })
})
