import { expect, test } from 'vitest'
import { noteFileRows } from './noteFiles'

test('nested mobile folders collapse whole branches without hiding similarly named folders', () => {
  const notes = ['Projects/A/Idea', 'Projects/Plan', 'Projects 2/Plan', 'Inbox'].map((title, id) => ({ id: String(id), title, content: '' }))
  const open = noteFileRows(notes, new Set())
  expect(open.filter(row => row.kind === 'note').map(row => [row.note.title, row.depth])).toEqual([['Projects/A/Idea', 2], ['Projects/Plan', 1], ['Projects 2/Plan', 1], ['Inbox', 0]])
  const collapsed = noteFileRows(notes, new Set(['Projects/']))
  expect(collapsed.filter(row => row.kind === 'note').map(row => row.note.title)).toEqual(['Projects 2/Plan', 'Inbox'])
  expect(collapsed[0]).toMatchObject({ kind: 'folder', path: 'Projects/', expanded: false })
})
