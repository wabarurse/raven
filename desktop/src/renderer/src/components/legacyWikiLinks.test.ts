import { expect, it } from 'vitest'
import { legacyWikiLinkUpdates } from './legacyWikiLinks'
import type { Link, Note } from '../lib/api/types'

const note = (id: string, content: string): Note => ({ id, title: content.split('\n')[0] || 'Empty note', content, isBookmarked: false, isPublic: false, createdAt: '', updatedAt: '' })
const link = (a: string, b: string, type: Link['entityBType'] = 'note'): Link => ({
  id: `${a}-${b}`, entityAType: 'note', entityAId: a, entityBType: type, entityBId: b, createdAt: '',
})

it('prepends all legacy relationships to both note endpoints and preserves every body byte', () => {
  const notes = [note('a', '# Alpha\n\nOriginal text\n'), note('b', 'Beta'), note('c', 'Gamma'), note('alone', 'Unlinked')]
  const links = [link('a', 'b'), link('c', 'a'), link('a', 'b'), link('a', 'a')]
  const updates = legacyWikiLinkUpdates(notes, links)
  expect(updates).toEqual([
    { id: 'a', content: '[[note:b|Beta]]\n[[note:c|Gamma]]\n\n# Alpha\n\nOriginal text\n' },
    { id: 'b', content: '[[note:a|# Alpha]]\n\nBeta' },
    { id: 'c', content: '[[note:a|# Alpha]]\n\nGamma' },
  ])
  const migrated = notes.map(n => ({ ...n, content: updates.find(u => u.id === n.id)?.content ?? n.content }))
  expect(legacyWikiLinkUpdates(migrated, links)).toEqual([])
})

it('leaves modern inline relationships in place, even after a rename', () => {
  const notes = [note('a', 'Text [[note:b|Old title]] here'), note('b', 'Renamed')]
  expect(legacyWikiLinkUpdates(notes, [link('a', 'b')])).toEqual([{ id: 'b', content: '[[note:a|Text   note:b Old title   here]]\n\nRenamed' }])
})

it('preserves other entity types and sanitizes aliases without linking deleted notes', () => {
  const notes = [note('a', ''), note('b', 'A [bracket] | label\nSecond line')]
  expect(legacyWikiLinkUpdates(notes, [link('a', 'b'), link('a', 'file-id', 'file'), link('a', 'deleted')])).toEqual([
    { id: 'a', content: '[[note:b|A  bracket    label]]\n[[file:file-id|file (file-id)]]\n\n' },
    { id: 'b', content: '[[note:a|Empty note]]\n\nA [bracket] | label\nSecond line' },
  ])
})

it('labels migrated relationships with stored titles regardless of the document body', () => {
  const a = { ...note('a', '# A body'), title: 'Project Atlas' }
  const b = { ...note('b', '# B body'), title: 'Sketches' }
  expect(legacyWikiLinkUpdates([a, b], [link('a', 'b')])).toEqual([
    { id: 'a', content: '[[note:b|Sketches]]\n\n# A body' },
    { id: 'b', content: '[[note:a|Project Atlas]]\n\n# B body' },
  ])
})
