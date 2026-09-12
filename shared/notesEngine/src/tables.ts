export type MarkdownTable = { from: number; to: number; rows: string[][]; align: ('left' | 'center' | 'right')[] }
export function splitTableRow(text: string): string[] {
  const value = text.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '')
  const cells: string[] = []
  let current = '', code = false, brackets = 0
  for (let i = 0; i < value.length; i++) {
    const char = value[i]
    if (char === '\\' && i + 1 < value.length) { current += char + value[++i]; continue }
    if (char === '`') code = !code
    if (!code && value.slice(i, i + 2) === '[[') brackets++
    if (!code && value.slice(i, i + 2) === ']]') brackets = Math.max(0, brackets - 1)
    if (char === '|' && !code && !brackets) { cells.push(current.trim()); current = '' } else current += char
  }
  cells.push(current.trim())
  return cells
}
export function findMarkdownTables(text: string): MarkdownTable[] {
  const lines = text.split('\n'), tables: MarkdownTable[] = []
  let offset = 0, fence = ''
  for (let i = 0; i < lines.length; i++) {
    const marker = /^\s*(`{3,}|~{3,})/.exec(lines[i])?.[1]
    if (marker) { fence = fence ? '' : marker; offset += lines[i].length + 1; continue }
    const separators = splitTableRow(lines[i + 1] ?? '')
    if (!fence && lines[i].includes('|') && separators.length > 0 && separators.every(cell => /^:?-{3,}:?$/.test(cell))) {
      const from = offset, rows = [splitTableRow(lines[i])]
      const align = separators.map(cell => cell.startsWith(':') && cell.endsWith(':') ? 'center' as const : cell.endsWith(':') ? 'right' as const : 'left' as const)
      offset += lines[i].length + lines[i + 1].length + 2
      i += 2
      while (i < lines.length && lines[i].trim() && lines[i].includes('|')) { rows.push(splitTableRow(lines[i])); offset += lines[i].length + 1; i++ }
      tables.push({ from, to: Math.min(text.length, offset - 1), rows, align })
      i--
    } else offset += lines[i].length + 1
  }
  return tables
}
export function serializeTable(table: MarkdownTable): string {
  const width = Math.max(table.align.length, ...table.rows.map(row => row.length))
  const row = (cells: string[]) => '| ' + Array.from({ length: width }, (_, i) => (cells[i] ?? '').replace(/\r?\n/g, '<br>')).join(' | ') + ' |'
  const separator = row(Array.from({ length: width }, (_, i) => table.align[i] === 'center' ? ':---:' : table.align[i] === 'right' ? '---:' : '---'))
  return [row(table.rows[0]), separator, ...table.rows.slice(1).map(row)].join('\n')
}
