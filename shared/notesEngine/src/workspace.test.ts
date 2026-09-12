import { expect, it } from 'vitest'
import { closeNote, emptyWorkspace, openNote, parseWorkspace, travelNote } from './workspace'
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
