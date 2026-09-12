import { EditorState, type StateCommand } from '@codemirror/state'
import { expect, it } from 'vitest'
import { formattingCommands } from './formattingCommands'
function run(command: StateCommand, doc: string, from: number, to = from) {
  let state = EditorState.create({ doc, selection: { anchor: from, head: to } })
  command({ state, dispatch: transaction => { state = transaction.state } })
  return state
}
it('wraps selected text and removes the same formatting without losing selection', () => {
  const bold = run(formattingCommands.bold, 'One word here', 4, 8)
  expect(bold.doc.toString()).toBe('One **word** here')
  expect(bold.sliceDoc(bold.selection.main.from, bold.selection.main.to)).toBe('word')
  const plain = run(formattingCommands.bold, bold.doc.toString(), 6, 10)
  expect(plain.doc.toString()).toBe('One word here')
})
it('formats every selected line and ignores an unselected trailing line', () => {
  const state = run(formattingCommands.quote, 'one\ntwo\nthree', 0, 8)
  expect(state.doc.toString()).toBe('> one\n> two\nthree')
})
it('does not mutate reading mode', () => {
  const state = EditorState.create({ doc: 'read', extensions: [EditorState.readOnly.of(true)] })
  expect(formattingCommands.bold({ state, dispatch: () => { throw new Error('should not edit') } })).toBe(false)
})
