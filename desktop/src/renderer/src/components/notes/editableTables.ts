import { StateField, type EditorState } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'
import { getMode } from 'strata-editor'
import { findMarkdownTables, serializeTable, type MarkdownTable } from '@notes-engine/tables'

class EditableTable extends WidgetType {
  constructor(readonly table: MarkdownTable, readonly original: string) { super() }
  eq(other: EditableTable) { return other.table.from === this.table.from && other.original === this.original }
  toDOM(view: EditorView) {
    const wrapper = document.createElement('div')
    wrapper.className = 'notes-table-widget'
    const table = document.createElement('table')
    let selected = { row: 1, column: 0 }
    const commit = (next: MarkdownTable, focus?: { row: number; column: number }) => {
      if (view.state.readOnly || view.state.sliceDoc(this.table.from, this.table.to) !== this.original) return
      view.dispatch({ changes: { from: this.table.from, to: this.table.to, insert: serializeTable(next) }, userEvent: 'input.table' })
      if (focus) requestAnimationFrame(() => view.dom.querySelector<HTMLInputElement>('[data-table-from="' + this.table.from + '"] [data-cell="' + focus.row + ':' + focus.column + '"]')?.focus())
    }
    const clone = () => ({ ...this.table, rows: this.table.rows.map(row => [...row]), align: [...this.table.align] })
    wrapper.dataset.tableFrom = String(this.table.from)
    this.table.rows.forEach((row, r) => {
      const tr = document.createElement('tr')
      row.forEach((value, c) => {
        const td = document.createElement(r === 0 ? 'th' : 'td')
        const input = document.createElement('input')
        input.value = value
        input.dataset.cell = r + ':' + c
        input.setAttribute('aria-label', 'Table row ' + (r + 1) + ' column ' + (c + 1))
        input.style.textAlign = this.table.align[c] ?? 'left'
        input.onfocus = () => { selected = { row: r, column: c } }
        const save = (focus?: { row: number; column: number }) => {
          if (input.value === value) return
          const next = clone(); next.rows[r][c] = input.value.replace(/(?<!\\)\|/g, '\\|'); commit(next, focus)
        }
        input.onblur = () => save()
        input.onkeydown = event => {
          if (event.key === 'Enter' || event.key === 'Tab') {
            event.preventDefault()
            let position = r * row.length + c + (event.shiftKey ? -1 : 1)
            position = Math.max(0, position)
            const nextRow = Math.floor(position / row.length), nextColumn = position % row.length
            const next = clone(); next.rows[r][c] = input.value.replace(/(?<!\\)\|/g, '\\|')
            if (nextRow >= next.rows.length) next.rows.push(row.map(() => ''))
            commit(next, { row: nextRow, column: nextColumn })
          }
          if (event.key === 'Escape') { input.value = value; input.blur(); view.focus() }
          event.stopPropagation()
        }
        td.append(input); tr.append(td)
      })
      table.append(tr)
    })
    const tools = document.createElement('div')
    tools.className = 'notes-table-tools'
    for (const [label, action] of [
      ['Add row', () => { const next = clone(); next.rows.splice(selected.row + 1, 0, next.rows[0].map(() => '')); commit(next) }],
      ['Add column', () => { const next = clone(); next.rows.forEach(row => row.splice(selected.column + 1, 0, '')); next.align.splice(selected.column + 1, 0, 'left'); commit(next) }],
      ['Delete row', () => { if (selected.row === 0 || this.table.rows.length < 2) return; const next = clone(); next.rows.splice(selected.row, 1); commit(next) }],
      ['Delete column', () => { if (this.table.rows[0].length < 2) return; const next = clone(); next.rows.forEach(row => row.splice(selected.column, 1)); next.align.splice(selected.column, 1); commit(next) }],
      ['Move row up', () => { const next = clone(), r = selected.row; if (r < 2) return; [next.rows[r - 1], next.rows[r]] = [next.rows[r], next.rows[r - 1]]; commit(next) }],
      ['Move row down', () => { const next = clone(), r = selected.row; if (r === 0 || r >= next.rows.length - 1) return; [next.rows[r], next.rows[r + 1]] = [next.rows[r + 1], next.rows[r]]; commit(next) }],
      ['Move column right', () => { const next = clone(), c = selected.column; if (c >= next.rows[0].length - 1) return; next.rows.forEach(row => { [row[c], row[c + 1]] = [row[c + 1], row[c]] }); [next.align[c], next.align[c + 1]] = [next.align[c + 1], next.align[c]]; commit(next) }],
      ['Move column left', () => { const next = clone(), c = selected.column; if (!c) return; next.rows.forEach(row => { [row[c - 1], row[c]] = [row[c], row[c - 1]] }); [next.align[c - 1], next.align[c]] = [next.align[c], next.align[c - 1]]; commit(next) }],
      ['Sort column', () => { const next = clone(); next.rows = [next.rows[0], ...next.rows.slice(1).sort((a, b) => (a[selected.column] ?? '').localeCompare(b[selected.column] ?? '', undefined, { numeric: true }))]; commit(next) }],
      ['Align column', () => { const next = clone(); const align = next.align[selected.column]; next.align[selected.column] = align === 'left' ? 'center' : align === 'center' ? 'right' : 'left'; commit(next) }],
    ] as const) {
      const button = document.createElement('button'); button.textContent = label; button.type = 'button'
      button.onmousedown = e => e.preventDefault(); button.onclick = action; tools.append(button)
    }
    wrapper.append(table, tools)
    return wrapper
  }
  ignoreEvent() { return true }
}
export function editableTableExtension() {
  const field = StateField.define({
    create: build,
    update: (_value, transaction) => build(transaction.state),
    provide: field => EditorView.decorations.from(field),
  })
  function build(state: EditorState) {
    if (getMode(state) !== 'live') return Decoration.none
    return Decoration.set(findMarkdownTables(state.doc.toString()).map(table => Decoration.replace({ widget: new EditableTable(table, state.sliceDoc(table.from, table.to)), block: true }).range(table.from, table.to)))
  }
  return field
}
