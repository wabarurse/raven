import type { StateCommand } from '@codemirror/state'
import { EditorSelection } from '@codemirror/state'

export const wrapSelection = (before: string, after = before): StateCommand => ({ state, dispatch }) => {
  if (state.readOnly) return false
  const changes = state.changeByRange(range => {
    const selected = state.sliceDoc(range.from, range.to)
    const outside = state.sliceDoc(Math.max(0, range.from - before.length), range.from) === before && state.sliceDoc(range.to, range.to + after.length) === after
    if (outside) return { changes: [{ from: range.from - before.length, to: range.from, insert: '' }, { from: range.to, to: range.to + after.length, insert: '' }], range: EditorSelection.range(range.from - before.length, range.to - before.length) }
    const text = selected || 'text'
    return { changes: { from: range.from, to: range.to, insert: before + text + after }, range: EditorSelection.range(range.from + before.length, range.from + before.length + text.length) }
  })
  dispatch(state.update(changes, { scrollIntoView: true, userEvent: 'input.format' }))
  return true
}

export const prefixLines = (prefix: string): StateCommand => ({ state, dispatch }) => {
  if (state.readOnly) return false
  const lineNumbers = new Set<number>()
  for (const range of state.selection.ranges) for (let n = state.doc.lineAt(range.from).number; n <= state.doc.lineAt(Math.max(range.from, range.to - 1)).number; n++) lineNumbers.add(n)
  const lines = [...lineNumbers].map(n => state.doc.line(n))
  const remove = lines.every(line => line.text.startsWith(prefix))
  dispatch(state.update({ changes: lines.map(line => ({ from: line.from, to: line.from + (remove ? prefix.length : 0), insert: remove ? '' : prefix })), userEvent: 'input.format' }))
  return true
}

export const formattingCommands = {
  bold: wrapSelection('**'), italic: wrapSelection('*'), strike: wrapSelection('~~'), highlight: wrapSelection('=='),
  code: wrapSelection('`'), link: wrapSelection('[', '](https://)'), wiki: wrapSelection('[[', ']]'),
  comment: wrapSelection('%%'), heading: prefixLines('## '), quote: prefixLines('> '), bullet: prefixLines('- '), ordered: prefixLines('1. '),
  callout: wrapSelection('> [!info] Note\n> ', ''), fence: wrapSelection('```\n', '\n```'),
}
