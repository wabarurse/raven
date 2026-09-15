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

it('scopes heading suggestions after # to that note, including local headings and aliases', () => {
  const heading = { ...target, label: 'Project notes#Details', target: 'note:target-id#Details', aliases: ['Project alias'], section: { name: 'Details', level: 3 } }
  const local = { ...heading, aliases: [], label: '#Local section', target: '#Local section', section: { name: 'Local section', level: 2 } }
  const other = { ...heading, aliases: [], id: 'other', label: 'Other#Details', target: 'Other#Details' }
  const create = vi.fn()
  const source = wikiLinkSource({ targets: () => [target, heading, local, other], pick: vi.fn(), create })
  for (const query of ['Project notes#', 'Project notes#det', 'note:target-id#D', 'Project alias#']) {
    const view = mount('[[' + query)
    const result = source(new CompletionContext(view.state, view.state.doc.length, false))!
    expect(result.options.map(option => option.label)).toEqual(['Project notes#Details'])
    expect(result.options[0].detail).toBe('Heading 3')
  }
  const localView = mount('[[#')
  expect(source(new CompletionContext(localView.state, 3, false))?.options.map(option => option.label)).toEqual(['#Local section'])
  const missing = mount('[[Project notes#Absent')
  expect(source(new CompletionContext(missing.state, missing.state.doc.length, false))?.options).toEqual([])
  const plain = mount('[[Project')
  expect(source(new CompletionContext(plain.state, plain.state.doc.length, false))?.options.map(option => option.label)).toEqual(['Project notes', 'Create new note: Project'])
  const view = mount('[[Project notes#Det]]', 19)
  const result = source(new CompletionContext(view.state, 19, false))!
  const option = result.options[0]
  if (typeof option.apply !== 'function') throw new Error('missing heading completion')
  option.apply(view, option, result.from, 19)
  expect(view.state.doc.toString()).toBe('[[note:target-id#Details]]')
  expect(create).not.toHaveBeenCalled()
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

it('offers creation for an empty query and uses typed text as the new note name', async () => {
  const create = vi.fn(async (label: string) => ({ ...target, label: label || 'new note (1)' }))
  const pick = vi.fn()
  const source = wikiLinkSource({ targets: () => [target], pick, create })
  const empty = mount('[[]]', 2)
  const emptyResult = source(new CompletionContext(empty.state, 2, false))!
  expect(emptyResult.options.map((option) => option.label)).toEqual(['Project notes', 'Create new note'])
  const view = mount('before [[New Project]] after', 20)
  const result = source(new CompletionContext(view.state, 20, false))!
  const option = result.options.find((completion) => completion.label === 'Create new note: New Project')!
  expect(option).toBeDefined()
  if (typeof option.apply === 'function') await option.apply(view, option, result.from, 20)
  expect(create).toHaveBeenCalledExactlyOnceWith('New Project')
  expect(pick).toHaveBeenCalledExactlyOnceWith({ ...target, label: 'New Project' })
  expect(view.state.doc.toString()).toBe('before [[note:target-id|New Project]] after')
  const emptyOption = emptyResult.options.at(-1)!
  if (typeof emptyOption.apply === 'function') await emptyOption.apply(empty, emptyOption, emptyResult.from, 2)
  expect(create).toHaveBeenLastCalledWith('')
  expect(empty.state.doc.toString()).toBe('[[note:target-id|new note (1)]]')
})

it('preserves source text when creation fails and permits retry', async () => {
  const create = vi.fn().mockRejectedValueOnce(new Error('Storage unavailable')).mockResolvedValue(target)
  const pick = vi.fn()
  const view = mount('[[New]]', 5)
  const result = wikiLinkSource({ targets: () => [], pick, create })(new CompletionContext(view.state, 5, false))!
  const option = result.options[0]
  expect(option).toBeDefined()
  if (typeof option.apply === 'function') await option.apply(view, option, result.from, 5)
  expect(view.state.doc.toString()).toBe('[[New]]')
  expect(pick).not.toHaveBeenCalled()
  if (typeof option.apply === 'function') await option.apply(view, option, result.from, 5)
  expect(pick).toHaveBeenCalledExactlyOnceWith(target)
})

it('does not insert into an edited or closed source while note creation is pending', async () => {
  for (const cancel of ['edit', 'close']) {
    let resolveCreation!: (value: typeof target) => void
    const create = vi.fn(() => new Promise<typeof target>((resolve) => { resolveCreation = resolve }))
    const pick = vi.fn()
    const view = mount('[[New]]', 5)
    const result = wikiLinkSource({ targets: () => [], pick, create })(new CompletionContext(view.state, 5, false))!
    const option = result.options[0]
    expect(option).toBeDefined()
    if (typeof option.apply !== 'function') throw new Error('missing create action')
    const pending = option.apply(view, option, result.from, 5)
    await option.apply(view, option, result.from, 5)
    expect(create).toHaveBeenCalledTimes(1)
    if (cancel === 'edit') view.dispatch({ changes: { from: 0, insert: 'changed ' } })
    else view.destroy()
    resolveCreation(target)
    await pending
    expect(pick).not.toHaveBeenCalled()
    expect(view.state.doc.toString()).toBe(cancel === 'edit' ? 'changed [[New]]' : '[[New]]')
  }
})


it('renders a migrated non-note reference and routes its original entity type', () => {
  const open = vi.fn()
  const view = mount('[[todo:todo-id|todo (todo-id)]]\n\nBody', undefined, open)
  const link = view.contentDOM.querySelector('[data-wikilink-target]')!
  expect(link.textContent).toBe('todo (todo-id)')
  link.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
  expect(open).toHaveBeenCalledExactlyOnceWith('todo', 'todo-id')
})
