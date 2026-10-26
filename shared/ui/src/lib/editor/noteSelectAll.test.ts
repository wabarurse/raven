import { afterEach, expect, it } from 'vitest'
import { EditorState } from '@codemirror/state'
import { EditorView, keymap } from '@codemirror/view'
import { defaultKeymap } from '@codemirror/commands'
import { noteSelectAllKeymap } from '@notes-engine/editorExtensions'
import { noteSelectAll } from './noteSelectAll'

const views: EditorView[] = []
afterEach(() => {
  views.splice(0).forEach((view) => view.destroy())
  document.body.replaceChildren()
})

function mount(doc = 'First line\nSecond line') {
  const view = new EditorView({
    parent: document.body,
    state: EditorState.create({
      doc,
      extensions: [keymap.of([...defaultKeymap, ...noteSelectAllKeymap]), noteSelectAll],
    }),
  })
  views.push(view)
  return view
}

function press(target: EventTarget, overrides: KeyboardEventInit = {}) {
  const mac = /Mac/.test(navigator.platform)
  const event = new KeyboardEvent('keydown', {
    key: 'a', code: 'KeyA', metaKey: mac, ctrlKey: !mac,
    bubbles: true, cancelable: true, ...overrides,
  })
  target.dispatchEvent(event)
  return event
}

it('selects only the active note from app chrome, repeatedly and for empty notes', () => {
  const button = document.createElement('button')
  button.textContent = 'Notes sidebar'
  document.body.append(button)
  for (const doc of ['First line\nSecond line', '']) {
    const view = mount(doc)
    button.focus()
    for (let i = 0; i < 2; i++) {
      expect(press(button).defaultPrevented).toBe(true)
      expect(view.state.selection.main.from).toBe(0)
      expect(view.state.selection.main.to).toBe(doc.length)
      expect(view.hasFocus).toBe(true)
      expect(view.state.doc.toString()).toBe(doc)
    }
    view.destroy()
  }
})

it('keeps the existing editor shortcut working', () => {
  const view = mount()
  view.focus()
  expect(press(view.contentDOM).defaultPrevented).toBe(true)
  expect(view.state.selection.main.to).toBe(view.state.doc.length)
})

it('leaves text fields, other editors, dialogs and menus in charge of selection', () => {
  const view = mount()
  for (const html of [
    '<input value="query">', '<textarea>query</textarea>', '<select><option>query</option></select>',
    '<div contenteditable="true"><span>Other editor</span></div>',
    '<div role="dialog"><button>Dialog action</button></div>',
    '<div role="menu"><button>Menu action</button></div>',
  ]) {
    const container = document.createElement('div')
    container.innerHTML = html
    document.body.append(container)
    const target = container.querySelector('span, button') ?? container.firstElementChild!
    expect(press(target).defaultPrevented).toBe(false)
    expect(view.state.selection.main.empty).toBe(true)
  }
})

it('ignores other keys, modified shortcuts, composition, and handled events', () => {
  const view = mount()
  for (const overrides of [
    { key: 'b', code: 'KeyB' }, { ctrlKey: false, metaKey: false }, { key: 'A', shiftKey: true },
    { altKey: true }, { isComposing: true },
  ]) expect(press(document.body, overrides).defaultPrevented, JSON.stringify(overrides)).toBe(false)
  document.body.addEventListener('keydown', (event) => event.preventDefault(), { once: true })
  press(document.body)
  expect(view.state.selection.main.empty).toBe(true)
})

it('removes the shortcut when the note closes and targets the next mounted note', () => {
  const previous = mount('Previous note')
  previous.destroy()
  expect(press(document.body).defaultPrevented).toBe(false)
  const current = mount('Current note')
  expect(press(document.body).defaultPrevented).toBe(true)
  expect(current.state.selection.main.to).toBe(current.state.doc.length)
  expect(previous.state.selection.main.empty).toBe(true)
})
