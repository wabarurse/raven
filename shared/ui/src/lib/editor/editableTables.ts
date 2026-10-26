// Obsidian-style tables in live preview. A markdown table renders as a real
// table; every cell is edited in place — the cell under the caret shows its
// source (`**bold**`, `[[link]]`), the rest stay rendered — and the row/column
// operations live in a right-click menu, not in a toolbar under the table.
// Tab/Shift-Tab, Enter and the arrow keys move between cells; Tab or Enter at
// the end adds a row. Every edit rewrites the table's markdown through
// `serializeTable`, so the note stays ordinary GFM.
import { Prec, StateField, type EditorState } from '@codemirror/state'
import { Decoration, EditorView, ViewPlugin, WidgetType, keymap } from '@codemirror/view'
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
type Caret = number | 'start' | 'end' | { x: number; edge: 'first' | 'last' }
const updates = new WeakMap<HTMLElement, (widget: EditableTable) => boolean>()
const cleanups = new WeakMap<HTMLElement, () => void>()
const pendingEdits = new WeakMap<EditorView, () => void>()

function focusAfterTable(view: EditorView, to: number): void {
  const needsLine = to === view.state.doc.length
  view.dispatch({
    changes: needsLine ? { from: to, insert: '\n' } : undefined,
    selection: { anchor: to + 1 },
    scrollIntoView: true,
    userEvent: needsLine ? 'input' : 'select',
  })
  view.focus()
}

/** Place a caret across text nodes (typing/paste may split the source node). */
function placeCaret(cell: HTMLElement, at: Caret, extend = false): void {
  let range = document.createRange()
  range.selectNodeContents(cell)
  if (typeof at === 'object') {
    const rects = Array.from(range.getClientRects()).filter((rect) => rect.height > 0)
    const edge = at.edge === 'first' ? rects[0] : rects.at(-1)
    const point = edge && document.caretRangeFromPoint?.(Math.max(edge.left, Math.min(edge.right, at.x)), (edge.top + edge.bottom) / 2)
    if (point && cell.contains(point.startContainer)) range = point
    else range.collapse(at.edge === 'first')
  } else {
    let offset = at === 'start' ? 0 : at === 'end' ? (cell.textContent?.length ?? 0) : at
    const walker = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT)
    let node: Node | null
    range.collapse(false)
    while ((node = walker.nextNode())) {
      if (offset <= (node.textContent?.length ?? 0)) { range.setStart(node, offset); range.collapse(true); break }
      offset -= node.textContent?.length ?? 0
    }
  }
  const selection = cell.ownerDocument.getSelection()
  if (extend && selection?.anchorNode && cell.contains(selection.anchorNode)) {
    selection.setBaseAndExtent(selection.anchorNode, selection.anchorOffset, range.startContainer, range.startOffset)
  } else { selection?.removeAllRanges(); selection?.addRange(range) }
}

function focusTableCell(view: EditorView, from: number, cell: Cell, caret: Caret = 'end'): void {
  const element = view.dom.querySelector<HTMLElement>(`[data-table-from="${from}"] [data-cell="${cell.row}:${cell.column}"]`)
  if (!element) return
  if (element === document.activeElement && element.getAttribute('contenteditable') !== 'true') element.blur()
  element.focus(); placeCaret(element, caret)
  element.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
}

/* ---------------------------------------------------------------- rendering */

// Source offsets for each rendered text node. Clicking **bo|ld** should reveal
// the source at **bo|ld**, not move the caret after the closing markers.
const sourceOffsets = new WeakMap<Node, number[]>()
function appendSource(into: HTMLElement, source: string, from: number): void {
  let text = ''
  const offsets = [from]
  for (let i = 0; i < source.length; i++) {
    if (source[i] === '\\' && source[i + 1] === '|') i++
    text += source[i]; offsets.push(from + i + 1)
  }
  const node = document.createTextNode(text)
  sourceOffsets.set(node, offsets); into.append(node)
}

// Inline markdown a cell can hold. Earliest match wins; bold/italic/strike/
// highlight render their inside recursively, code and links are literal.
const INLINE: [RegExp, (m: RegExpExecArray, into: HTMLElement, options: EditableTableOptions, from: number) => void][] = [
  [/<br\s*\/?>/i, (_m, into) => into.append(document.createElement('br'))],
  [/`([^`]+)`/, (m, into, _options, from) => { const code = document.createElement('code'); appendSource(code, m[1], from + 1); into.append(code) }],
  [/!?\[\[([^\]|]+?)(?:\\?\|([^\]]*))?\]\]/, (m, into, _options, from) => { // a `|` inside a cell is written `\|`
    const link = document.createElement('span')
    link.className = 'cm-wikilink'
    link.dataset.wikilinkTarget = m[1].trim()
    if (m[2] !== undefined) link.dataset.wikilinkAlias = m[2]
    const label = m[2] ?? m[1].trim()
    appendSource(link, label, from + (m[2] !== undefined ? m[0].indexOf('|') + 1 : m[0].indexOf(label)))
    into.append(link)
  }],
  [/\[([^\]]+)\]\(([^)\s]+)\)/, (m, into, options, from) => { const link = document.createElement('span'); link.className = 'cm-link notes-table-link'; link.dataset.href = m[2]; renderCellMarkdown(m[1], link, options, from + 1); into.append(link) }],
  [/https?:\/\/[^\s<]+[^\s<.,;:!?)]/, (m, into, _options, from) => { const link = document.createElement('span'); link.className = 'cm-link notes-table-link'; link.dataset.href = m[0]; appendSource(link, m[0], from); into.append(link) }],
  [/\*\*(.+?)\*\*/, (m, into, options, from) => { const el = document.createElement('strong'); renderCellMarkdown(m[1], el, options, from + 2); into.append(el) }],
  [/~~(.+?)~~/, (m, into, options, from) => { const el = document.createElement('del'); renderCellMarkdown(m[1], el, options, from + 2); into.append(el) }],
  [/==(.+?)==/, (m, into, options, from) => { const el = document.createElement('mark'); renderCellMarkdown(m[1], el, options, from + 2); into.append(el) }],
  [/(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?!\*)/, (m, into, options, from) => { const el = document.createElement('em'); renderCellMarkdown(m[1], el, options, from + 1); into.append(el) }],
  [/(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)/, (m, into, options, from) => { const el = document.createElement('em'); renderCellMarkdown(m[1], el, options, from + 1); into.append(el) }],
]

/** Render one cell's markdown source into `into` (escaped `\|` shows as `|`). */
export function renderCellMarkdown(source: string, into: HTMLElement, options: EditableTableOptions = {}, from = 0): void {
  let rest = source
  while (rest) {
    let first: { index: number; match: RegExpExecArray; render: (typeof INLINE)[number][1] } | null = null
    for (const [pattern, render] of INLINE) {
      const match = pattern.exec(rest)
      if (match && (!first || match.index < first.index)) first = { index: match.index, match, render }
    }
    if (!first) { appendSource(into, rest, from); return }
    if (first.index) appendSource(into, rest.slice(0, first.index), from)
    first.render(first.match, into, options, from + first.index)
    from += first.index + first.match[0].length
    rest = rest.slice(first.index + first.match[0].length)
  }
}

/* ------------------------------------------------------------------ widget */

class EditableTable extends WidgetType {
  constructor(readonly table: MarkdownTable, readonly original: string, readonly options: EditableTableOptions) { super() }
  eq(other: EditableTable) { return other.table.from === this.table.from && other.original === this.original }
  ignoreEvent() { return true }
  updateDOM(dom: HTMLElement) { return updates.get(dom)?.(this) ?? false }
  destroy(dom: HTMLElement) { cleanups.get(dom)?.() }
  get estimatedHeight() { return this.table.rows.length * 38 + 24 }

  toDOM(view: EditorView) {
    const { options } = this
    let table = this.table, original = this.original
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
    const focusCell = (cell: Cell, caret: Caret = 'end') => focusTableCell(view, table.from, cell, caret)
    const commit = (next: MarkdownTable, focus?: Cell, caret: Caret = 'end'): boolean => {
      if (view.state.readOnly || view.state.sliceDoc(table.from, table.to) !== original) return false
      const text = serializeTable(next)
      if (text === original) return false
      editing = null
      view.dispatch({ changes: { from: table.from, to: table.to, insert: text }, userEvent: 'input.table' })
      // A structural edit rebuilds the widget synchronously; otherwise updateDOM
      // preserves its cells. In either case focus the current destination now.
      if (focus) focusTableCell(view, table.from, focus, caret)
      view.requestMeasure()
      return true
    }
    /** Write the edited cell (if it changed) and move the caret to `focus`. */
    const go = (focus: Cell, caret: Caret = 'end') => {
      const next = current()
      if (focus.row >= next.rows.length) next.rows.push(next.rows[0].map(() => ''))
      if (!commit(next, focus, caret)) focusCell(focus, caret)
    }

    const render = (cell: HTMLTableCellElement, value: string) => {
      cell.replaceChildren()
      cell.removeAttribute('contenteditable')
      renderCellMarkdown(value, cell, options)
    }
    const startEdit = (cell: HTMLTableCellElement, at: Cell, value: string) => {
      if (view.state.readOnly || (editing && editing.element === cell)) return
      cell.textContent = value
      cell.setAttribute('contenteditable', 'true')
      editing = { ...at, element: cell, value }
      pendingEdits.set(view, endEdit)
      const offset = clickOffset ?? value.length
      clickOffset = null
      placeCaret(cell, offset)
      view.requestMeasure()
    }
    const endEdit = () => {
      if (pendingEdits.get(view) === endEdit) pendingEdits.delete(view)
      if (!editing) return
      const { element, row, column, value } = editing
      const text = escapePipes(element.textContent ?? '')
      editing = null
      if (text === value) { render(element, value); view.requestMeasure(); return }
      const next = clone(); next.rows[row][column] = text
      if (!commit(next)) render(element, text)
    }
    /** Commit before measuring the destination: the table may have changed size. */
    const leave = (forward: boolean) => {
      endEdit()
      const currentTable = findMarkdownTables(view.state.doc.toString()).find((t) => t.from === table.from)
      const from = currentTable?.from ?? table.from, to = currentTable?.to ?? table.to
      let anchor: number
      if (forward) {
        focusAfterTable(view, to)
        return
      } else if (from === 0) {
        view.dispatch({ changes: { from: 0, insert: '\n' } }); anchor = 0
      } else anchor = from - 1
      view.dispatch({ selection: { anchor }, scrollIntoView: true, userEvent: 'select' })
      view.focus()
    }
    const caretOffset = (cell: HTMLElement): { at: number; length: number; collapsed: boolean } => {
      const selection = window.getSelection()
      const length = cell.textContent?.length ?? 0
      if (!selection?.rangeCount || !cell.contains(selection.focusNode)) return { at: length, length, collapsed: true }
      const range = document.createRange()
      range.selectNodeContents(cell); range.setEnd(selection.focusNode!, selection.focusOffset)
      return { at: range.toString().length, length, collapsed: selection.isCollapsed }
    }
    // Native Up/Down must still traverse wrapped lines inside a cell. Cross
    // a row boundary only when the caret is on the first/last visual line.
    const atVerticalEdge = (cell: HTMLElement, forward: boolean): boolean => {
      const selection = window.getSelection()
      if (!selection?.rangeCount) return true
      const caret = selection.getRangeAt(0).getBoundingClientRect()
      const range = document.createRange(); range.selectNodeContents(cell)
      const rects = Array.from(range.getClientRects()).filter((rect) => rect.height > 0)
      const edge = forward ? rects.at(-1) : rects[0]
      return !edge || !caret.height || Math.abs(caret.top - edge.top) < 2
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
        { text: 'insert row above', enabled: row > 0, action: run((t) => { t.rows.splice(row, 0, blank()); return { row, column } }) },
        { text: 'insert row below', action: run((t) => { t.rows.splice(row + 1, 0, blank()); return { row: row + 1, column } }) },
        { text: 'delete row', enabled: row > 0, action: run((t) => { t.rows.splice(row, 1); return { row: Math.min(row, t.rows.length - 1), column } }) },
        { text: 'move row up', enabled: row > 1, action: run(swapRows(row, row - 1)) },
        { text: 'move row down', enabled: row > 0 && row < rows - 1, action: run(swapRows(row, row + 1)) },
        { text: 'insert column left', action: run((t) => { for (const r of t.rows) r.splice(column, 0, ''); t.align.splice(column, 0, 'left'); return { row, column } }) },
        { text: 'insert column right', action: run((t) => { for (const r of t.rows) r.splice(column + 1, 0, ''); t.align.splice(column + 1, 0, 'left'); return { row, column: column + 1 } }) },
        { text: 'delete column', enabled: width > 1, action: run((t) => { for (const r of t.rows) r.splice(column, 1); t.align.splice(column, 1); return { row, column: Math.min(column, width - 2) } }) },
        { text: 'move column left', enabled: column > 0, action: run(swapColumns(column, column - 1)) },
        { text: 'move column right', enabled: column < width - 1, action: run(swapColumns(column, column + 1)) },
        { text: 'align left', enabled: next.align[column] !== 'left', action: run(align('left')) },
        { text: 'align center', enabled: next.align[column] !== 'center', action: run(align('center')) },
        { text: 'align right', enabled: next.align[column] !== 'right', action: run(align('right')) },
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
        cell.setAttribute('aria-label', 'table row ' + (r + 1) + ' column ' + (c + 1))
        cell.style.textAlign = table.align[c] ?? 'left'
        render(cell, value)
        cells.set(key, cell)
        cell.addEventListener('mousedown', (event) => {
          const target = event.target as HTMLElement
          const wiki = target.closest<HTMLElement>('[data-wikilink-target]'), link = target.closest<HTMLElement>('[data-href]')
          if (event.button === 0 && editing?.element !== cell && (wiki || link)) {
            event.preventDefault()
            editing?.element.blur()
            if (wiki) options.openWiki?.(wiki.dataset.noteTarget ?? wiki.dataset.wikilinkTarget!)
            else if (link) options.openLink?.(link.dataset.href!)
            return
          }
          if (event.button !== 0 || editing?.element === cell) return
          const point = document.caretRangeFromPoint?.(event.clientX, event.clientY)
          if (point && cell.contains(point.startContainer)) clickOffset = sourceOffsets.get(point.startContainer)?.[point.startOffset] ?? null
          // Own the focus transition. The browser's default mousedown would
          // otherwise run after blur committed/re-rendered the previous cell.
          event.preventDefault()
          cell.focus()
        })
        cell.addEventListener('focus', () => startEdit(cell, at, table.rows[r][c] ?? ''))
        cell.addEventListener('blur', () => { if (editing?.element === cell) endEdit() })
        cell.addEventListener('paste', (event) => { event.preventDefault(); insertText((event.clipboardData?.getData('text/plain') ?? '').replace(/\r?\n/g, '<br>')) })
        cell.addEventListener('contextmenu', (event) => {
          event.preventDefault()
          const items = menuItems(at)
          void (options.contextMenu ?? domMenu)(items, event)
        })
        cell.addEventListener('input', () => view.requestMeasure())
        cell.addEventListener('keydown', (event) => {
          if (event.isComposing) return
          event.stopPropagation()
          const mod = event.metaKey || event.ctrlKey
          const { at: caret, length, collapsed } = caretOffset(cell)
          const arrow = !mod && !event.altKey && !event.shiftKey && collapsed
          const verticalCaret = (forward: boolean): Caret => {
            const selection = window.getSelection()
            const rect = selection?.rangeCount ? selection.getRangeAt(0).getBoundingClientRect() : null
            return rect?.height ? { x: rect.left, edge: forward ? 'first' : 'last' } : caret
          }
          const last = r === table.rows.length - 1
          if (event.key === 'Tab') {
            event.preventDefault()
            const index = r * width + c + (event.shiftKey ? -1 : 1)
            if (index < 0) { leave(false); return }
            go({ row: Math.floor(index / width), column: index % width })
          } else if (event.key === 'Enter') {
            event.preventDefault()
            if (event.shiftKey) { insertText('<br>'); return }
            go({ row: r + 1, column: c })
          } else if (event.key === 'Escape') {
            event.preventDefault(); leave(true)
          } else if (event.key === 'Home') { event.preventDefault(); placeCaret(cell, 'start', event.shiftKey) }
          else if (event.key === 'End') { event.preventDefault(); placeCaret(cell, 'end', event.shiftKey) }
          else if (!collapsed && !event.shiftKey && !mod && !event.altKey && (event.key === 'ArrowLeft' || event.key === 'ArrowRight')) {
            event.preventDefault()
            const selection = window.getSelection()
            if (event.key === 'ArrowLeft') selection?.collapseToStart(); else selection?.collapseToEnd()
          }
          else if (event.key === 'ArrowUp' && arrow && atVerticalEdge(cell, false)) { event.preventDefault(); if (r > 0) go({ row: r - 1, column: c }, verticalCaret(false)); else leave(false) }
          else if (event.key === 'ArrowDown' && arrow && atVerticalEdge(cell, true)) { event.preventDefault(); if (!last) go({ row: r + 1, column: c }, verticalCaret(true)); else leave(true) }
          else if (event.key === 'ArrowLeft' && arrow && caret === 0) { event.preventDefault(); if (c > 0 || r > 0) go(c > 0 ? { row: r, column: c - 1 } : { row: r - 1, column: width - 1 }, 'end'); else leave(false) }
          else if (event.key === 'ArrowRight' && arrow && caret === length) { event.preventDefault(); if (c < width - 1 || !last) go(c < width - 1 ? { row: r, column: c + 1 } : { row: r + 1, column: 0 }, 'start'); else leave(true) }
          else if (mod && !event.altKey && (event.key === 'b' || event.key === 'i' || event.key === 'u')) { event.preventDefault(); if (event.key !== 'u') wrapSelection(event.key === 'b' ? '**' : '*') }
        })
        tr.append(cell)
      }
      element.append(tr)
    })
    wrapper.append(element)
    cleanups.set(wrapper, () => { if (pendingEdits.get(view) === endEdit) pendingEdits.delete(view) })
    updates.set(wrapper, (widget) => {
      const next = widget.table
      if (next.rows.length !== table.rows.length || Math.max(next.align.length, ...next.rows.map((row) => row.length)) !== width) return false
      table = next; original = widget.original
      wrapper.dataset.tableFrom = String(table.from)
      for (const [key, cell] of cells) {
        const [row, column] = key.split(':').map(Number)
        cell.style.textAlign = table.align[column] ?? 'left'
        if (editing?.element !== cell) render(cell, table.rows[row][column] ?? '')
      }
      // Keep the clicked DOM node alive when blur commits the previous cell,
      // and retain a pending cell edit when text elsewhere shifts this table.
      return true
    })
    return wrapper
  }
}

/* --------------------------------------------------------------- DOM menu */

/** The fallback context menu (tests, no native menu): a small list at the pointer, dismissed by a click elsewhere or Escape. */
function domMenu(items: TableMenuItem[], event: MouseEvent): void {
  document.querySelector('.notes-table-menu')?.remove()
  const menu = document.createElement('div')
  menu.className = 'knowledge-context-menu notes-table-menu'
  menu.setAttribute('role', 'menu')
  menu.setAttribute('aria-label', 'table')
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
  const field = StateField.define({
    create: build,
    // Only a document (or mode) change can move or alter a table; keeping the
    // set otherwise keeps a cell's focus across cursor and selection updates.
    update: (value, transaction) => transaction.docChanged || getMode(transaction.startState) !== getMode(transaction.state) ? build(transaction.state) : value,
    provide: (field) => [EditorView.decorations.from(field), EditorView.atomicRanges.of((view) => view.state.field(field))],
  })
  const enter = (forward: boolean, vertical: boolean) => (view: EditorView): boolean => {
    const { main, ranges } = view.state.selection
    if (!view.hasFocus || view.state.readOnly || !main.empty || ranges.length !== 1) return false
    const moved = vertical ? view.moveVertically(main, forward) : view.moveByChar(main, forward)
    let table: MarkdownTable | undefined
    const decorations = view.state.field(field)
    decorations.between(Math.min(main.head, moved.head), Math.max(main.head, moved.head), (from, to, decoration) => {
      if ((forward ? main.head <= from && moved.head >= from : main.head >= to && moved.head <= to) && decoration.spec.widget instanceof EditableTable) {
        table ??= decoration.spec.widget.table
      }
    })
    if (!table) return false
    const target: MarkdownTable = table
    let column = forward ? 0 : target.align.length - 1
    const row = forward ? 0 : target.rows.length - 1
    let caret: Caret = forward ? 'start' : 'end'
    if (vertical) {
      const x = view.coordsAtPos(main.head)?.left
      if (x !== undefined) {
        caret = { x, edge: forward ? 'first' : 'last' }
        const cells = Array.from(view.dom.querySelectorAll<HTMLElement>(`[data-table-from="${target.from}"] [data-cell^="${row}:"]`))
        const closest = cells.reduce<HTMLElement | undefined>((best, cell) => {
          const distance = (el: HTMLElement) => { const rect = el.getBoundingClientRect(); return Math.max(rect.left - x, x - rect.right, 0) }
          return !best || distance(cell) < distance(best) ? cell : best
        }, undefined)
        if (closest) column = Number(closest.dataset.cell!.split(':')[1])
      }
    }
    focusTableCell(view, target.from, { row, column }, caret)
    return true
  }
  const trailingClick = ViewPlugin.define((view) => {
    const mousedown = (event: MouseEvent) => {
      if (event.button !== 0 || event.shiftKey || event.altKey || event.ctrlKey || event.metaKey || view.state.readOnly) return
      let table: MarkdownTable | undefined
      view.state.field(field).between(view.state.doc.length, view.state.doc.length, (_from, to, decoration) => {
        if (to === view.state.doc.length && decoration.spec.widget instanceof EditableTable) table = decoration.spec.widget.table
      })
      if (!table) return
      const wrapper = view.dom.querySelector<HTMLElement>(`[data-table-from="${table.from}"]`)
      const grid = wrapper?.querySelector('table')
      // Only blank space beneath the final grid belongs to this gesture.
      // Cells, text, modifier selections and scrollbars keep native handling.
      if (!grid || (event.target !== wrapper && event.target !== view.contentDOM && event.target !== view.scrollDOM)) return
      const target = event.target as HTMLElement, bounds = target.getBoundingClientRect()
      const right = bounds.right - (target.offsetWidth - target.clientWidth) * (bounds.width / target.offsetWidth)
      const bottom = bounds.bottom - (target.offsetHeight - target.clientHeight) * (bounds.height / target.offsetHeight)
      if (event.clientY < grid.getBoundingClientRect().bottom || event.clientX >= right || event.clientY >= bottom) return
      event.preventDefault()
      pendingEdits.get(view)?.()
      focusAfterTable(view, view.state.doc.length)
    }
    // Capture also reaches the widget's bottom padding (ignoreEvent=true) and
    // scroll-area whitespace outside contentDOM, before CM snaps to prior text.
    view.scrollDOM.addEventListener('mousedown', mousedown, true)
    return { destroy: () => view.scrollDOM.removeEventListener('mousedown', mousedown, true) }
  })
  return [field, trailingClick, EditorView.domEventObservers({
    // CodeMirror computes a mouse selection before it focuses the editor.
    // Committing from the ensuing cell blur would map that selection through
    // an entire table replacement (and can select/delete the following text).
    // Flush first, before CodeMirror captures any positions for the gesture.
    mousedown: (_event, view) => pendingEdits.get(view)?.(),
    touchstart: (_event, view) => pendingEdits.get(view)?.(),
  }), Prec.high(keymap.of([
    { key: 'ArrowDown', run: enter(true, true) }, { key: 'ArrowUp', run: enter(false, true) },
    { key: 'ArrowRight', run: enter(true, false) }, { key: 'ArrowLeft', run: enter(false, false) },
  ]))]
}
