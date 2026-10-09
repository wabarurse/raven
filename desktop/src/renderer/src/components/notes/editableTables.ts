// Obsidian-style tables in live preview. A markdown table renders as a real
// table; every cell is edited in place — the cell under the caret shows its
// source (`**bold**`, `[[link]]`), the rest stay rendered — and the row/column
// operations live in a right-click menu, not in a toolbar under the table.
// Tab/Shift-Tab, Enter and the arrow keys move between cells; Tab or Enter at
// the end adds a row. Every edit rewrites the table's markdown through
// `serializeTable`, so the note stays ordinary GFM.
import { StateField, type EditorState } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { getMode } from 'strata-editor'
import { findMarkdownTables, serializeTable, type MarkdownTable } from '@notes-engine/tables'

export type TableMenuItem = { text: string; enabled?: boolean; action: () => void }
export type EditableTableOptions = {
  /** Show a cell's context menu (desktop v2 passes the native menu from its Bridge). Default: a small DOM menu at the pointer. */
  contextMenu?: (items: TableMenuItem[], event: MouseEvent) => void | Promise<void>
  /** A `[text](url)` link (or bare URL) in a cell was clicked. */
  openLink?: (href: string) => void
  /** A `[[wiki link]]` in a cell was clicked; gets the raw target (`Note#Heading`). */
  openWiki?: (target: string) => void
}

type Cell = { row: number; column: number }

/* ---------------------------------------------------------------- rendering */

// Inline markdown a cell can hold. Earliest match wins; bold/italic/strike/
// highlight render their inside recursively, code and links are literal.
const INLINE: [RegExp, (m: RegExpExecArray, into: HTMLElement, options: EditableTableOptions) => void][] = [
  [/<br\s*\/?>/i, (_m, into) => into.append(document.createElement('br'))],
  [/`([^`]+)`/, (m, into) => { const code = document.createElement('code'); code.textContent = m[1]; into.append(code) }],
  [/!?\[\[([^\]|]+?)(?:\\?\|([^\]]*))?\]\]/, (m, into) => { // a `|` inside a cell is written `\|`
    const link = document.createElement('span')
    link.className = 'cm-wikilink'
    link.dataset.wikilinkTarget = m[1].trim()
    if (m[2] !== undefined) link.dataset.wikilinkAlias = m[2]
    link.textContent = m[2] ?? m[1].trim()
    into.append(link)
  }],
  [/\[([^\]]+)\]\(([^)\s]+)\)/, (m, into, options) => { const link = document.createElement('span'); link.className = 'cm-link notes-table-link'; link.dataset.href = m[2]; renderCellMarkdown(m[1], link, options); into.append(link) }],
  [/https?:\/\/[^\s<]+[^\s<.,;:!?)]/, (m, into) => { const link = document.createElement('span'); link.className = 'cm-link notes-table-link'; link.dataset.href = m[0]; link.textContent = m[0]; into.append(link) }],
  [/\*\*(.+?)\*\*/, (m, into, options) => { const el = document.createElement('strong'); renderCellMarkdown(m[1], el, options); into.append(el) }],
  [/~~(.+?)~~/, (m, into, options) => { const el = document.createElement('del'); renderCellMarkdown(m[1], el, options); into.append(el) }],
  [/==(.+?)==/, (m, into, options) => { const el = document.createElement('mark'); renderCellMarkdown(m[1], el, options); into.append(el) }],
  [/(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?!\*)/, (m, into, options) => { const el = document.createElement('em'); renderCellMarkdown(m[1], el, options); into.append(el) }],
  [/(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)/, (m, into, options) => { const el = document.createElement('em'); renderCellMarkdown(m[1], el, options); into.append(el) }],
]

/** Render one cell's markdown source into `into` (escaped `\|` shows as `|`). */
export function renderCellMarkdown(source: string, into: HTMLElement, options: EditableTableOptions = {}): void {
  let rest = source
  while (rest) {
    let first: { index: number; match: RegExpExecArray; render: (typeof INLINE)[number][1] } | null = null
    for (const [pattern, render] of INLINE) {
      const match = pattern.exec(rest)
      if (match && (!first || match.index < first.index)) first = { index: match.index, match, render }
    }
    if (!first) { into.append(rest.replace(/\\\|/g, '|')); return }
    if (first.index) into.append(rest.slice(0, first.index).replace(/\\\|/g, '|'))
    first.render(first.match, into, options)
    rest = rest.slice(first.index + first.match[0].length)
  }
}

/* ------------------------------------------------------------------ widget */

class EditableTable extends WidgetType {
  constructor(readonly table: MarkdownTable, readonly original: string, readonly options: EditableTableOptions) { super() }
  eq(other: EditableTable) { return other.table.from === this.table.from && other.original === this.original }
  ignoreEvent() { return true }
  get estimatedHeight() { return this.table.rows.length * 38 + 24 }

  toDOM(view: EditorView) {
    const { table, options } = this
    const wrapper = document.createElement('div')
    wrapper.className = 'notes-table-widget'
    wrapper.dataset.tableFrom = String(table.from)
    wrapper.setAttribute('contenteditable', 'false') // only the cell being edited is editable
    const element = document.createElement('table')
    element.className = 'notes-table'
    const width = Math.max(table.align.length, ...table.rows.map((row) => row.length))
    const cells = new Map<string, HTMLTableCellElement>()
    let editing: (Cell & { element: HTMLTableCellElement; value: string }) | null = null
    let clickOffset: number | null = null

    const clone = (): MarkdownTable => ({ ...table, rows: table.rows.map((row) => Array.from({ length: width }, (_, i) => row[i] ?? '')), align: Array.from({ length: width }, (_, i) => table.align[i] ?? 'left') })
    const escapePipes = (text: string) => text.replace(/(?<!\\)\|/g, '\\|')
    /** The table as it is now, the cell being edited included. */
    const current = (): MarkdownTable => {
      const next = clone()
      if (editing) next.rows[editing.row][editing.column] = escapePipes(editing.element.textContent ?? '')
      return next
    }
    const focusCell = (cell: Cell) => cells.get(cell.row + ':' + cell.column)?.focus()
    const commit = (next: MarkdownTable, focus?: Cell): boolean => {
      if (view.state.readOnly || view.state.sliceDoc(table.from, table.to) !== this.original) return false
      const text = serializeTable(next)
      if (text === this.original) return false
      editing = null
      view.dispatch({ changes: { from: table.from, to: table.to, insert: text }, userEvent: 'input.table' })
      // The widget is rebuilt for the new text; land on the asked-for cell once it exists.
      if (focus) requestAnimationFrame(() => view.dom.querySelector<HTMLElement>('[data-table-from="' + table.from + '"] [data-cell="' + focus.row + ':' + focus.column + '"]')?.focus())
      return true
    }
    /** Write the edited cell (if it changed) and move the caret to `focus`. */
    const go = (focus: Cell) => {
      const next = current()
      if (focus.row >= next.rows.length) next.rows.push(next.rows[0].map(() => ''))
      if (!commit(next, focus)) focusCell(focus)
    }

    const render = (cell: HTMLTableCellElement, value: string) => {
      cell.replaceChildren()
      cell.removeAttribute('contenteditable')
      renderCellMarkdown(value, cell, options)
    }
    const startEdit = (cell: HTMLTableCellElement, at: Cell, value: string) => {
      if (view.state.readOnly || (editing && editing.element === cell)) return
      const rendered = cell.textContent ?? ''
      cell.textContent = value
      cell.setAttribute('contenteditable', 'true')
      editing = { ...at, element: cell, value }
      // Caret where the click landed when the source reads like the rendering (no markup), else at the end.
      const offset = clickOffset !== null && rendered === value ? clickOffset : value.length
      clickOffset = null
      const range = document.createRange()
      if (cell.firstChild) range.setStart(cell.firstChild, Math.min(offset, value.length)); else range.setStart(cell, 0)
      range.collapse(true)
      const selection = window.getSelection()
      selection?.removeAllRanges(); selection?.addRange(range)
    }
    const endEdit = () => {
      if (!editing) return
      const { element, row, column, value } = editing
      const text = escapePipes(element.textContent ?? '')
      editing = null
      if (text === value) { render(element, value); return }
      const next = clone(); next.rows[row][column] = text
      if (!commit(next)) render(element, text)
    }
    const caretOffset = (cell: HTMLElement): { at: number; length: number } => {
      const selection = window.getSelection()
      const length = cell.textContent?.length ?? 0
      if (!selection?.rangeCount || !cell.contains(selection.anchorNode)) return { at: length, length }
      const range = selection.getRangeAt(0).cloneRange()
      range.setStart(cell, 0)
      return { at: range.toString().length, length }
    }
    const insertText = (text: string) => {
      const selection = window.getSelection()
      if (!selection?.rangeCount) return
      const range = selection.getRangeAt(0)
      range.deleteContents()
      const node = document.createTextNode(text)
      range.insertNode(node)
      range.setStartAfter(node); range.collapse(true)
      selection.removeAllRanges(); selection.addRange(range)
    }
    const wrapSelection = (marker: string) => {
      const selection = window.getSelection()
      if (!selection?.rangeCount) return
      const range = selection.getRangeAt(0)
      const inner = range.toString()
      range.deleteContents()
      const node = document.createTextNode(marker + inner + marker)
      range.insertNode(node)
      range.setStart(node, marker.length); range.setEnd(node, marker.length + inner.length)
      selection.removeAllRanges(); selection.addRange(range)
    }

    const menuItems = ({ row, column }: Cell): TableMenuItem[] => {
      const next = current()
      const rows = next.rows.length
      const run = (change: (t: MarkdownTable) => Cell | void) => () => { const t = current(); const focus = change(t) ?? { row, column }; editing = null; if (!commit(t, focus)) focusCell(focus) }
      const blank = () => next.rows[0].map(() => '')
      const swapRows = (a: number, b: number) => (t: MarkdownTable) => { [t.rows[a], t.rows[b]] = [t.rows[b], t.rows[a]]; return { row: b, column } }
      const swapColumns = (a: number, b: number) => (t: MarkdownTable) => { for (const r of t.rows) [r[a], r[b]] = [r[b], r[a]]; [t.align[a], t.align[b]] = [t.align[b], t.align[a]]; return { row, column: b } }
      const align = (value: MarkdownTable['align'][number]) => (t: MarkdownTable) => { t.align[column] = value }
      return [
        { text: 'Insert row above', enabled: row > 0, action: run((t) => { t.rows.splice(row, 0, blank()); return { row, column } }) },
        { text: 'Insert row below', action: run((t) => { t.rows.splice(row + 1, 0, blank()); return { row: row + 1, column } }) },
        { text: 'Delete row', enabled: row > 0, action: run((t) => { t.rows.splice(row, 1); return { row: Math.min(row, t.rows.length - 1), column } }) },
        { text: 'Move row up', enabled: row > 1, action: run(swapRows(row, row - 1)) },
        { text: 'Move row down', enabled: row > 0 && row < rows - 1, action: run(swapRows(row, row + 1)) },
        { text: 'Insert column left', action: run((t) => { for (const r of t.rows) r.splice(column, 0, ''); t.align.splice(column, 0, 'left'); return { row, column } }) },
        { text: 'Insert column right', action: run((t) => { for (const r of t.rows) r.splice(column + 1, 0, ''); t.align.splice(column + 1, 0, 'left'); return { row, column: column + 1 } }) },
        { text: 'Delete column', enabled: width > 1, action: run((t) => { for (const r of t.rows) r.splice(column, 1); t.align.splice(column, 1); return { row, column: Math.min(column, width - 2) } }) },
        { text: 'Move column left', enabled: column > 0, action: run(swapColumns(column, column - 1)) },
        { text: 'Move column right', enabled: column < width - 1, action: run(swapColumns(column, column + 1)) },
        { text: 'Align left', enabled: next.align[column] !== 'left', action: run(align('left')) },
        { text: 'Align center', enabled: next.align[column] !== 'center', action: run(align('center')) },
        { text: 'Align right', enabled: next.align[column] !== 'right', action: run(align('right')) },
      ]
    }

    table.rows.forEach((row, r) => {
      const tr = document.createElement('tr')
      for (let c = 0; c < width; c++) {
        const value = row[c] ?? ''
        const at = { row: r, column: c }
        const cell = document.createElement(r === 0 ? 'th' : 'td')
        const key = r + ':' + c
        cell.dataset.cell = key
        cell.tabIndex = 0
        cell.setAttribute('aria-label', 'Table row ' + (r + 1) + ' column ' + (c + 1))
        cell.style.textAlign = table.align[c] ?? 'left'
        render(cell, value)
        cells.set(key, cell)
        cell.addEventListener('mousedown', (event) => {
          const target = event.target as HTMLElement
          const wiki = target.closest<HTMLElement>('[data-wikilink-target]'), link = target.closest<HTMLElement>('[data-href]')
          if (event.button === 0 && !editing && (wiki || link)) {
            event.preventDefault()
            if (wiki) options.openWiki?.(wiki.dataset.noteTarget ?? wiki.dataset.wikilinkTarget!)
            else if (link) options.openLink?.(link.dataset.href!)
            return
          }
          if (event.button !== 0 || editing?.element === cell) return
          const point = document.caretRangeFromPoint?.(event.clientX, event.clientY)
          if (point) { const range = point.cloneRange(); range.setStart(cell, 0); clickOffset = range.toString().length }
        })
        cell.addEventListener('focus', () => startEdit(cell, at, value))
        cell.addEventListener('blur', () => { if (editing?.element === cell) endEdit() })
        cell.addEventListener('paste', (event) => { event.preventDefault(); insertText((event.clipboardData?.getData('text/plain') ?? '').replace(/\r?\n/g, '<br>')) })
        cell.addEventListener('contextmenu', (event) => {
          event.preventDefault()
          const items = menuItems(at)
          void (options.contextMenu ?? domMenu)(items, event)
        })
        cell.addEventListener('keydown', (event) => {
          event.stopPropagation()
          const mod = event.metaKey || event.ctrlKey
          const { at: caret, length } = caretOffset(cell)
          const last = r === table.rows.length - 1
          if (event.key === 'Tab') {
            event.preventDefault()
            const index = r * width + c + (event.shiftKey ? -1 : 1)
            if (index < 0) return
            go({ row: Math.floor(index / width), column: index % width })
          } else if (event.key === 'Enter') {
            event.preventDefault()
            if (event.shiftKey) { insertText('<br>'); return }
            go({ row: r + 1, column: c })
          } else if (event.key === 'Escape') {
            event.preventDefault(); cell.blur(); view.focus()
          } else if (event.key === 'ArrowUp' && r > 0 && !event.shiftKey) { event.preventDefault(); go({ row: r - 1, column: c }) }
          else if (event.key === 'ArrowDown' && !last && !event.shiftKey) { event.preventDefault(); go({ row: r + 1, column: c }) }
          else if (event.key === 'ArrowLeft' && caret === 0 && !event.shiftKey && (c > 0 || r > 0)) { event.preventDefault(); go(c > 0 ? { row: r, column: c - 1 } : { row: r - 1, column: width - 1 }) }
          else if (event.key === 'ArrowRight' && caret === length && !event.shiftKey && (c < width - 1 || !last)) { event.preventDefault(); go(c < width - 1 ? { row: r, column: c + 1 } : { row: r + 1, column: 0 }) }
          else if (mod && !event.altKey && (event.key === 'b' || event.key === 'i' || event.key === 'u')) { event.preventDefault(); if (event.key !== 'u') wrapSelection(event.key === 'b' ? '**' : '*') }
        })
        tr.append(cell)
      }
      element.append(tr)
    })
    wrapper.append(element)
    return wrapper
  }
}

/* --------------------------------------------------------------- DOM menu */

/** The fallback context menu (v1, tests): a small list at the pointer, dismissed by a click elsewhere or Escape. */
function domMenu(items: TableMenuItem[], event: MouseEvent): void {
  document.querySelector('.notes-table-menu')?.remove()
  const menu = document.createElement('div')
  menu.className = 'knowledge-context-menu notes-table-menu'
  menu.setAttribute('role', 'menu')
  menu.setAttribute('aria-label', 'Table')
  const close = () => { menu.remove(); document.removeEventListener('mousedown', outside, true); document.removeEventListener('keydown', key, true) }
  const outside = (e: Event) => { if (!menu.contains(e.target as Node)) close() }
  const key = (e: KeyboardEvent) => { if (e.key === 'Escape') { e.stopPropagation(); close() } }
  for (const item of items) {
    const button = document.createElement('button')
    button.type = 'button'
    button.setAttribute('role', 'menuitem')
    button.textContent = item.text
    button.disabled = item.enabled === false
    button.addEventListener('mousedown', (e) => e.preventDefault()) // keep the cell's focus (and its pending edit)
    button.addEventListener('click', () => { close(); item.action() })
    menu.append(button)
  }
  document.body.append(menu)
  const { innerWidth, innerHeight } = window
  const { width, height } = menu.getBoundingClientRect()
  menu.style.left = Math.max(0, Math.min(event.clientX, innerWidth - width - 4)) + 'px'
  menu.style.top = Math.max(0, Math.min(event.clientY, innerHeight - height - 4)) + 'px'
  document.addEventListener('mousedown', outside, true)
  document.addEventListener('keydown', key, true)
}

/* -------------------------------------------------------------- extension */

export function editableTableExtension(options: EditableTableOptions = {}) {
  const build = (state: EditorState) => {
    if (getMode(state) !== 'live') return Decoration.none
    return Decoration.set(findMarkdownTables(state.doc.toString()).map((table) => Decoration.replace({ widget: new EditableTable(table, state.sliceDoc(table.from, table.to), options), block: true }).range(table.from, table.to)))
  }
  return StateField.define({
    create: build,
    // Only a document (or mode) change can move or alter a table; keeping the
    // set otherwise keeps a cell's focus across cursor and selection updates.
    update: (value, transaction) => transaction.docChanged || getMode(transaction.startState) !== getMode(transaction.state) ? build(transaction.state) : value,
    provide: (field) => EditorView.decorations.from(field),
  })
}
