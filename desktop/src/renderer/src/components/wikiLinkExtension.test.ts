import { afterEach, expect, it, vi } from 'vitest'
import { acceptCompletion, closeBrackets, closeCompletion, CompletionContext, currentCompletions, insertBracket } from '@codemirror/autocomplete'
import { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown } from '@codemirror/lang-markdown'
import { modeField } from 'strata-editor'
import { wikiLinkExtension, wikiLinkSource } from './wikiLinkExtension'

const target = { type: 'note' as const, id: 'target-id', label: 'Project notes' }
const views: EditorView[] = []

afterEach(() => {
  views.splice(0).forEach((view) => view.destroy())
  document.body.replaceChildren()
})

function mount(doc: string, cursor = doc.length, open = vi.fn(), pick = vi.fn()) {
  const view = new EditorView({
    parent: document.body,
    state: EditorState.create({
      doc,
      selection: { anchor: cursor },
      extensions: [markdown(), modeField, closeBrackets(), wikiLinkExtension({ targets: () => [target], pick, open })],
    }),
  })
  views.push(view)
  return view
}

it('offers case-insensitive entity matches only inside double brackets', () => {
  const source = wikiLinkSource({ targets: () => [target], pick: vi.fn() })
  for (const text of ['[[', 'see [[pRoJ']) {
    const view = mount(text)
    const result = source(new CompletionContext(view.state, text.length, false))
    expect(result?.options.map((option) => option.label)).toEqual(['Project notes'])
  }
  for (const text of ['[', 'Project', '[[missing', '\\[[Project', '```\n[[Project', '    [[Project', '[[Project]]']) {
    const view = mount(text)
    expect(source(new CompletionContext(view.state, text.length, false))?.options ?? [], text).toEqual([])
  }
  const code = mount('`[[Project`', 10)
  expect(source(new CompletionContext(code.state, 10, false))).toBeNull()
})

it('opens while typing with auto-paired brackets, supports cancellation and keyboard acceptance', async () => {
  const pick = vi.fn()
  const view = mount('', 0, vi.fn(), pick)
  view.focus()
  function type(text: string) {
    for (const character of text) {
      const transaction = insertBracket(view.state, character)
      if (transaction) view.dispatch(transaction)
      else {
        const pos = view.state.selection.main.head
        view.dispatch({ changes: { from: pos, insert: character }, selection: { anchor: pos + 1 }, userEvent: 'input.type' })
      }
    }
  }
  type('[[')
  await vi.waitFor(() => expect(currentCompletions(view.state).map((option) => option.label)).toEqual(['Project notes']))
  expect(closeCompletion(view)).toBe(true)
  expect(pick).not.toHaveBeenCalled()
  type('Proj')
  await vi.waitFor(() => expect(acceptCompletion(view)).toBe(true))
  expect(view.state.doc.toString()).toBe('[[note:target-id|Project notes]]')
  expect(pick).toHaveBeenCalledExactlyOnceWith(target)
})

it('replaces the query and auto-paired closers once, preserving surrounding text', () => {
  const pick = vi.fn()
  const view = mount('before [[Pro]] after', 12)
  const result = wikiLinkSource({ targets: () => [target], pick })(new CompletionContext(view.state, 12, false))!
  const option = result.options[0]
  expect(typeof option.apply).toBe('function')
  if (typeof option.apply === 'function') option.apply(view, option, result.from, 12)
  expect(view.state.doc.toString()).toBe('before [[note:target-id|Project notes]] after')
  expect(view.state.selection.main.head).toBe('before [[note:target-id|Project notes]]'.length)
  expect(pick).toHaveBeenCalledExactlyOnceWith(target)
})

it('renders a durable reference and navigates without editing it', () => {
  const open = vi.fn()
  const doc = 'See [[note:target-id|Project notes]]\nnext'
  const view = mount(doc, doc.length, open)
  expect(view.contentDOM.firstElementChild?.textContent).toBe('See Project notes')
  const link = view.contentDOM.querySelector('[data-wikilink-target]')!
  link.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
  expect(open).toHaveBeenCalledExactlyOnceWith('note', 'target-id')
  expect(view.state.doc.toString()).toBe(doc)
})

it('reveals references for editing and ignores code', () => {
  const doc = '[[note:target-id|Project notes]]'
  expect(mount(doc).contentDOM.textContent).toBe(doc)
  for (const text of ['`' + doc + '`\nnext', '```\n' + doc + '\n```\nnext']) {
    expect(mount(text).contentDOM.querySelector('[data-wikilink-target]')).toBeNull()
  }
})
