import { describe, expect, it } from 'vitest'
import { closeNote, emptyWorkspace, GRAPH_TAB, hnoteTab, openNote, parseWorkspace, reorderTab, splitFromTab, tabEntityId, tabKind, travelNote } from './workspace'
it('restores tabs and traverses history without creating loops', () => {
  let state = openNote(openNote(emptyWorkspace(), 'a'), 'b')
  expect(state.back).toEqual(['a'])
  state = travelNote(state, 'back')
  expect(state.active).toBe('a')
  expect(state.forward).toEqual(['b'])
  state = travelNote(state, 'forward')
  expect(state.active).toBe('b')
  expect(parseWorkspace(JSON.stringify(state))).toEqual(state)
  expect(closeNote(state, 'b')).toEqual({ tabs: ['a'], active: 'a', back: ['a'], forward: [] })
})

describe('tab drag and drop', () => {
  const three = openNote(openNote(openNote(emptyWorkspace(), 'a'), 'b'), 'c')
  it('reorders a dragged tab before or after the tab it is dropped on', () => {
    expect(reorderTab(three, 'c', 'a').tabs).toEqual(['c', 'a', 'b'])
    expect(reorderTab(three, 'a', 'c', 'after').tabs).toEqual(['b', 'c', 'a'])
    expect(reorderTab(three, 'a', 'b', 'before').tabs).toEqual(['a', 'b', 'c'])
    expect(reorderTab(three, 'a', 'a')).toBe(three)
    expect(reorderTab(three, 'missing', 'a')).toBe(three)
    expect(reorderTab(three, 'c', 'a').active).toBe('c')
  })
  it('opens a dragged inactive tab in the split pane and keeps the active note', () => {
    expect(splitFromTab(three, 'a')).toEqual({ workspace: three, split: 'a' })
    expect(splitFromTab(three, 'a', 'b')).toEqual({ workspace: three, split: 'a' })
  })
  it('moves the active tab to the split pane and activates a neighbour', () => {
    const result = splitFromTab(three, 'c')
    expect(result.split).toBe('c')
    expect(result.workspace.active).toBe('b')
    expect(result.workspace.tabs).toEqual(['a', 'b', 'c'])
    expect(result.workspace.back.at(-1)).toBe('c')
    const first = splitFromTab({ ...three, active: 'a' }, 'a')
    expect(first.workspace.active).toBe('b')
    expect(first.split).toBe('a')
  })
  it('swaps panes when the active tab is dropped while another tab is already split', () => {
    const result = splitFromTab(three, 'c', 'a')
    expect(result.workspace.active).toBe('a')
    expect(result.split).toBe('c')
  })
  it('cannot split with a single tab or a tab that is already split', () => {
    const one = openNote(emptyWorkspace(), 'a')
    expect(splitFromTab(one, 'a')).toEqual({ workspace: one, split: undefined })
    expect(splitFromTab(three, 'a', 'a')).toEqual({ workspace: three, split: 'a' })
    expect(splitFromTab(three, 'missing')).toEqual({ workspace: three, split: undefined })
  })
})

describe('tab kinds', () => {
  it('tells notes, handwritten notes and the graph apart by id shape', () => {
    expect(tabKind('abc-123')).toBe('note')
    expect(tabKind(hnoteTab('hn-1'))).toBe('hnote')
    expect(tabKind(GRAPH_TAB)).toBe('graph')
    expect(tabEntityId(hnoteTab('hn-1'))).toBe('hn-1')
    expect(tabEntityId('abc-123')).toBe('abc-123')
  })
  it('lets every kind share one workspace', () => {
    const ws = openNote(openNote(openNote(emptyWorkspace(), 'n1'), hnoteTab('hn-1')), GRAPH_TAB)
    expect(ws.tabs).toEqual(['n1', 'hnote:hn-1', 'graph'])
    expect(closeNote(ws, GRAPH_TAB).active).toBe('hnote:hn-1')
  })
})
