import { describe, expect, it } from 'vitest'
import {
  insertChecklist,
  parseTaskLink,
  renderInteractiveChecklists,
  toggleTaskAtOffset,
} from './notesEngineUtils'

describe('insertChecklist', () => {
  it('creates a task at the cursor and leaves the cursor after its marker', () => {
    expect(insertChecklist('buy milk', { start: 0, end: 0 })).toEqual({
      content: '- [ ] buy milk',
      selection: { start: 6, end: 6 },
    })
  })

  it('preserves indentation and existing list prefixes', () => {
    expect(insertChecklist('  - nested', { start: 4, end: 4 })).toEqual({
      content: '  - [ ] nested',
      selection: { start: 8, end: 8 },
    })
    expect(insertChecklist('1. ordered', { start: 3, end: 3 }).content).toBe(
      '1. [ ] ordered',
    )
  })

  it('is idempotent for an existing checked or unchecked task', () => {
    expect(insertChecklist('- [ ] open', { start: 7, end: 7 }).content).toBe('- [ ] open')
    expect(insertChecklist('- [x] done', { start: 7, end: 7 }).content).toBe('- [x] done')
  })

  it('converts every selected line and keeps the text selected', () => {
    expect(insertChecklist('one\ntwo', { start: 0, end: 7 })).toEqual({
      content: '- [ ] one\n- [ ] two',
      selection: { start: 0, end: 19 },
    })
  })

  it('does not include a line when the selection ends at its start', () => {
    expect(insertChecklist('one\ntwo', { start: 0, end: 4 }).content).toBe('- [ ] one\ntwo')
  })
})

describe('interactive checklist rendering', () => {
  it('renders task markers as offset-bearing links and leaves ordinary brackets alone', () => {
    expect(renderInteractiveChecklists('- [ ] open\n1. [X] done\n[ ] plain')).toBe(
      '- [☐](twozero-task:2:0) open\n1. [☑](twozero-task:14:1) done\n[ ] plain',
    )
  })

  it('parses only valid private task links', () => {
    expect(parseTaskLink('twozero-task:12:1')).toEqual({ offset: 12, checked: true })
    expect(parseTaskLink('https://example.com')).toBeNull()
    expect(parseTaskLink('twozero-task:nope:0')).toBeNull()
  })

  it('checks and unchecks only a marker at the encoded offset', () => {
    expect(toggleTaskAtOffset('- [ ] open', 2)).toBe('- [x] open')
    expect(toggleTaskAtOffset('- [X] done', 2)).toBe('- [ ] done')
    expect(toggleTaskAtOffset('plain', 2)).toBe('plain')
  })
})
