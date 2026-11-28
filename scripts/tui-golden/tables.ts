// shared/notesEngine/src/tables.ts — where a row splits into cells, which lines of a note are a
// table, and the text a table is written back as; plus `escapePipes` of the desktop's table
// widget (the deleted Svelte UI's src/lib/editor/editableTables.ts), which is a closure there and is repeated
// here verbatim. The terminal editor's grid (`raven-core` `tables.rs`) must agree on all of it.
import { findMarkdownTables, serializeTable, splitTableRow, type MarkdownTable } from '../../shared/notesEngine/src/tables'

type Cases = { rows: string[]; docs: string[]; tables: { rows: string[][]; align: MarkdownTable['align'] }[] }

const escapePipes = (text: string) => text.replace(/(?<!\\)\|/g, '\\|')

export function tables(cases: Cases): unknown {
  return {
    split: cases.rows.map(row => ({ row, cells: splitTableRow(row), escaped: escapePipes(row) })),
    find: cases.docs.map(text => ({
      text,
      tables: findMarkdownTables(text).map(table => ({
        source: text.slice(table.from, table.to), rows: table.rows, align: table.align, serialized: serializeTable(table),
      })),
    })),
    serialize: cases.tables.map(({ rows, align }) => ({ rows, align, text: serializeTable({ from: 0, to: 0, rows, align }) })),
  }
}
