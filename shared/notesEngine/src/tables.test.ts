import { expect, it } from 'vitest'
import { findMarkdownTables, serializeTable, splitTableRow } from './tables'
it('does not split escaped pipes, code or wiki aliases into extra cells', () => {
  expect(splitTableRow('| a\\|b | [[Target|Alias]] | `x|y` |')).toEqual(['a\\|b', '[[Target|Alias]]', '`x|y`'])
})
it('preserves table boundaries and alignment after a cell edit', () => {
  const text = 'Intro\n\n| Name | Value |\n| --- | ---: |\n| Alpha | 1 |\n\nAfter'
  const table = findMarkdownTables(text)[0]
  expect(text.slice(table.from, table.to)).toBe('| Name | Value |\n| --- | ---: |\n| Alpha | 1 |')
  table.rows[1][1] = '2'
  expect(serializeTable(table)).toContain('| Alpha | 2 |')
  expect(serializeTable(table)).toContain('| --- | ---: |')
})
it('ignores tables in fenced code', () => {
  expect(findMarkdownTables('```\n| A | B |\n| --- | --- |\n```')).toEqual([])
})
