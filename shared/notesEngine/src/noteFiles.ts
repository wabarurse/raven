import type { NoteDocument } from './knowledge'

export type NoteFileRow = { kind: 'folder'; path: string; name: string; depth: number; expanded: boolean }
  | { kind: 'note'; note: NoteDocument; depth: number }

/** Flatten only expanded branches, so mobile can virtualize the file explorer. */
export function noteFileRows(notes: readonly NoteDocument[], collapsed: ReadonlySet<string>): NoteFileRow[] {
  const rows: NoteFileRow[] = []
  function visit(prefix: string, depth: number) {
    const children = notes.filter(note => note.title.startsWith(prefix))
    const folders = [...new Set(children.flatMap(note => { const tail = note.title.slice(prefix.length); return tail.includes('/') ? [tail.split('/')[0]] : [] }))].sort((a, b) => a.localeCompare(b))
    for (const name of folders) {
      const path = prefix + name + '/'
      rows.push({ kind: 'folder', path, name, depth, expanded: !collapsed.has(path) })
      if (!collapsed.has(path)) visit(path, depth + 1)
    }
    for (const note of children) if (!note.title.slice(prefix.length).includes('/')) rows.push({ kind: 'note', note, depth })
  }
  visit('', 0)
  return rows
}
