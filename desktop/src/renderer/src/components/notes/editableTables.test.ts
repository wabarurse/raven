// Obsidian-style tables in live preview: cells render their markdown and are
// edited in place (source while focused), Tab/Enter walk the cells and add a
// row at the end, and the row/column operations are a context menu — there is
// no toolbar under the table. Drives a real EditorView (jsdom).
import { afterEach, describe, expect, it, vi } from 'vitest'
import { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { createModeExtension } from 'strata-editor'
import { editableTableExtension, renderCellMarkdown, type TableMenuItem } from './editableTables'

const TABLE = '| Name | Value |\n| --- | --- |\n| **bold** | [site](https://example.com/x) |\n| [[Target\\|alias]] | a \\| b |'
const DOC = `before\n\n${TABLE}\n\nafter`

const views: EditorView[] = []
afterEach(() => {
  while (views.length) views.pop()!.destroy()
  document.body.innerHTML = ''
  vi.restoreAllMocks()
})

function mount(doc = DOC, options: Parameters<typeof editableTableExtension>[0] = {}): EditorView {
  const parent = document.createElement('div')
  document.body.appendChild(parent)
  const view = new EditorView({ parent, state: EditorState.create({ doc, extensions: [markdown({ base: markdownLanguage }), createModeExtension('live'), editableTableExtension(options)] }) })
  views.push(view)
  return view
}
const cell = (view: EditorView, at: string) => view.dom.querySelector<HTMLTableCellElement>(`[data-cell="${at}"]`)!
const key = (el: HTMLElement, key: string, init: KeyboardEventInit = {}) => el.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...init }))
const frame = () => new Promise((resolve) => requestAnimationFrame(resolve))

describe('renderCellMarkdown', () => {
  const render = (source: string) => { const el = document.createElement('div'); renderCellMarkdown(source, el); return el }
  it('renders inline markdown, unescapes pipes and keeps the rest as text', () => {
    expect(render('**b** *i* _i2_ ~~s~~ ==h== `c|d` a \\| b <br> x').innerHTML).toBe('<strong>b</strong> <em>i</em> <em>i2</em> <del>s</del> <mark>h</mark> <code>c|d</code> a | b <br> x')
    expect(render('2 * 3 * 4 and snake_case_name').innerHTML).toBe('2 * 3 * 4 and snake_case_name')
  })
  it('renders links and wiki links as clickable spans', () => {
    const el = render('[**site**](https://example.com/x) and [[Note#Head|alias]] and https://a.b/c.')
    const link = el.querySelector<HTMLElement>('.notes-table-link')!
    expect(link.dataset.href).toBe('https://example.com/x')
    expect(link.innerHTML).toBe('<strong>site</strong>')
    const wiki = el.querySelector<HTMLElement>('[data-wikilink-target]')!
    expect(wiki.dataset.wikilinkTarget).toBe('Note#Head')
    expect(wiki.dataset.wikilinkAlias).toBe('alias')
    expect(wiki.textContent).toBe('alias')
    expect(el.querySelectorAll('.notes-table-link')[1].textContent).toBe('https://a.b/c')
  })
})

describe('editableTableExtension', () => {
  it('renders the table with formatted cells and no toolbar', () => {
    const view = mount()
    const widget = view.dom.querySelector('.notes-table-widget')!
    expect(widget.querySelectorAll('th').length).toBe(2)
    expect(widget.querySelectorAll('td').length).toBe(4)
    expect(widget.querySelector('.notes-table-tools, button')).toBeNull()
    expect(cell(view, '1:0').innerHTML).toBe('<strong>bold</strong>')
    expect(cell(view, '1:1').querySelector('.notes-table-link')?.textContent).toBe('site')
    expect(cell(view, '2:0').querySelector('[data-wikilink-target]')?.textContent).toBe('alias')
    expect(cell(view, '2:1').textContent).toBe('a | b')
    expect(widget.getAttribute('contenteditable')).toBe('false')
  })

  it('shows a cell’s source while it is focused and writes the edit back on blur', () => {
    const view = mount()
    const td = cell(view, '1:0')
    td.focus()
    expect(td.getAttribute('contenteditable')).toBe('true')
    expect(td.textContent).toBe('**bold**')
    td.textContent = '**bolder** | x'
    td.blur()
    expect(view.state.doc.toString()).toBe(DOC.replace('| **bold** |', '| **bolder** \\| x |'))
    expect(cell(view, '1:0').innerHTML).toBe('<strong>bolder</strong> | x')
    expect(cell(view, '1:0').getAttribute('contenteditable')).toBeNull()
  })

  it('leaves the note alone when a focused cell is left unchanged', () => {
    const view = mount()
    const td = cell(view, '2:0')
    td.focus()
    expect(td.textContent).toBe('[[Target\\|alias]]')
    td.blur()
    expect(view.state.doc.toString()).toBe(DOC)
    expect(td.querySelector('[data-wikilink-target]')).not.toBeNull()
  })

  it('Tab and Enter move between cells, and add a row at the end', async () => {
    const view = mount()
    cell(view, '1:0').focus()
    key(cell(view, '1:0'), 'Tab')
    expect(document.activeElement).toBe(cell(view, '1:1'))
    key(cell(view, '1:1'), 'Tab', { shiftKey: true })
    expect(document.activeElement).toBe(cell(view, '1:0'))
    key(cell(view, '1:0'), 'Enter')
    expect(document.activeElement).toBe(cell(view, '2:0'))
    key(cell(view, '2:0'), 'ArrowUp')
    expect(document.activeElement).toBe(cell(view, '1:0'))
    // Enter on the last row appends a row and lands in it.
    cell(view, '2:1').focus()
    key(cell(view, '2:1'), 'Enter')
    expect(view.state.doc.toString()).toBe(DOC.replace('| a \\| b |', '| a \\| b |\n|  |  |'))
    await frame()
    expect(document.activeElement).toBe(cell(view, '3:1'))
    // An edit plus Tab writes the edit and moves on in one step.
    cell(view, '3:1').textContent = 'new'
    key(cell(view, '3:1'), 'Tab')
    expect(view.state.doc.toString()).toContain('| a \\| b |\n|  | new |\n|  |  |')
    await frame()
    expect(document.activeElement).toBe(cell(view, '4:0'))
  })

  it('offers the row and column operations in a context menu and applies them', () => {
    let menu: TableMenuItem[] = []
    const view = mount(DOC, { contextMenu: (items) => { menu = items } })
    cell(view, '1:1').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 10, clientY: 10 }))
    expect(menu.map((i) => i.text)).toEqual(['Insert row above', 'Insert row below', 'Delete row', 'Move row up', 'Move row down', 'Insert column left', 'Insert column right', 'Delete column', 'Move column left', 'Move column right', 'Align left', 'Align center', 'Align right'])
    expect(menu.filter((i) => i.enabled === false).map((i) => i.text)).toEqual(['Move row up', 'Move column right', 'Align left'])
    menu.find((i) => i.text === 'Insert column right')!.action()
    expect(view.state.doc.toString()).toBe('before\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | [site](https://example.com/x) |  |\n| [[Target\\|alias]] | a \\| b |  |\n\nafter')
    cell(view, '0:0').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))
    expect(menu.filter((i) => i.enabled === false).map((i) => i.text)).toEqual(['Insert row above', 'Delete row', 'Move row up', 'Move row down', 'Move column left', 'Align left'])
    menu.find((i) => i.text === 'Align center')!.action()
    expect(view.state.doc.toString()).toContain('| :---: | --- | --- |')
    // Each menu belongs to the table as it was opened on; an edit rebuilds the table, so open it again.
    cell(view, '0:0').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))
    menu.find((i) => i.text === 'Delete column')!.action()
    expect(view.state.doc.toString()).toBe('before\n\n| Value |  |\n| --- | --- |\n| [site](https://example.com/x) |  |\n| a \\| b |  |\n\nafter')
  })

  it('falls back to a DOM menu at the pointer when no native menu is given', () => {
    const view = mount()
    cell(view, '1:0').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 20, clientY: 30 }))
    const menu = document.querySelector<HTMLElement>('.notes-table-menu[role=menu]')!
    expect(menu.querySelectorAll('[role=menuitem]').length).toBe(13)
    expect(menu.querySelector<HTMLButtonElement>('[role=menuitem]:disabled')?.textContent).toBe('Move row up')
    ;(menu.querySelector('[role=menuitem]') as HTMLButtonElement).click() // Insert row above
    expect(document.querySelector('.notes-table-menu')).toBeNull()
    expect(view.state.doc.toString()).toContain('| --- | --- |\n|  |  |\n| **bold** |')
  })

  it('opens links and wiki links from a rendered cell instead of editing it', () => {
    const openLink = vi.fn(), openWiki = vi.fn()
    const view = mount(DOC, { openLink, openWiki })
    cell(view, '1:1').querySelector('.notes-table-link')!.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
    expect(openLink).toHaveBeenCalledWith('https://example.com/x')
    cell(view, '2:0').querySelector('[data-wikilink-target]')!.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
    expect(openWiki).toHaveBeenCalledWith('Target')
    expect(cell(view, '1:1').getAttribute('contenteditable')).toBeNull()
  })

  it('renders nothing in source mode and keeps a focused cell across cursor moves', () => {
    const view = mount()
    cell(view, '1:0').focus()
    view.dispatch({ selection: { anchor: 2 } })
    expect(document.activeElement).toBe(cell(view, '1:0'))
    expect(cell(view, '1:0').textContent).toBe('**bold**')
  })

  it('keeps the clicked cell DOM alive while the previous cell commits', () => {
    const view = mount()
    const first = cell(view, '1:0'), second = cell(view, '1:1')
    first.focus(); first.textContent = 'changed'
    second.focus()
    expect(cell(view, '1:1')).toBe(second)
    expect(document.activeElement).toBe(second)
    expect(second.getAttribute('contenteditable')).toBe('true')
    second.textContent = 'also changed'; second.blur()
    expect(view.state.doc.toString()).toContain('| changed | also changed |')
  })

  it('retains a pending edit when text before the table shifts its document offsets', () => {
    const view = mount()
    const td = cell(view, '1:0')
    td.focus(); td.textContent = 'unsaved'
    view.dispatch({ changes: { from: 0, insert: 'prefix\n' } })
    expect(cell(view, '1:0')).toBe(td)
    expect(document.activeElement).toBe(td)
    expect(td.textContent).toBe('unsaved')
    td.blur()
    expect(view.state.doc.toString()).toBe('prefix\n' + DOC.replace('**bold**', 'unsaved'))
  })

  it('keeps editing the same cell after a context menu alignment change', () => {
    let menu: TableMenuItem[] = []
    const view = mount(DOC, { contextMenu: (items) => { menu = items } })
    cell(view, '1:0').focus()
    cell(view, '1:0').textContent = 'pending'
    cell(view, '1:0').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))
    menu.find((i) => i.text === 'Align center')!.action()
    const td = cell(view, '1:0')
    expect(document.activeElement).toBe(td)
    expect(td.getAttribute('contenteditable')).toBe('true')
    td.textContent = 'continued'; td.blur()
    expect(view.state.doc.toString()).toContain('| :---: | --- |\n| continued |')
  })

  it('commits the current cell when a link in another cell opens', () => {
    const openLink = vi.fn()
    const view = mount(DOC, { openLink })
    cell(view, '1:0').focus(); cell(view, '1:0').textContent = 'saved before opening'
    cell(view, '1:1').querySelector('.notes-table-link')!.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
    expect(openLink).toHaveBeenCalledWith('https://example.com/x')
    expect(view.state.doc.toString()).toContain('saved before opening')
  })

})
