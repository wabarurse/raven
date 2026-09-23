import { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { describe, expect, it } from 'vitest'
import { refineHighlight, refineRangeOf, showRefineRange } from './refineHighlight'

/** A bare editor with the highlight extension. */
function editor(doc: string) {
  const view = new EditorView({ state: EditorState.create({ doc, extensions: [refineHighlight()] }) })
  return view
}

describe('refineHighlight', () => {
  it('lights the range, follows edits and clears', () => {
    const view = editor('keep this line\nrefine this line')
    showRefineRange(view, { from: 15, to: 31 })
    expect(refineRangeOf(view)).toEqual({ from: 15, to: 31 })
    // An edit before the range shifts it along.
    view.dispatch({ changes: { from: 0, to: 0, insert: 'xx' } })
    expect(refineRangeOf(view)).toEqual({ from: 17, to: 33 })
    showRefineRange(view, null)
    expect(refineRangeOf(view)).toBeNull()
    view.destroy()
  })

  it('setting the same range again does nothing, so the animation never restarts', () => {
    const view = editor('a note to refine')
    showRefineRange(view, { from: 0, to: 16 })
    let dispatches = 0
    const original = view.dispatch.bind(view)
    view.dispatch = ((...args: Parameters<typeof original>) => { dispatches++; return original(...args) }) as typeof view.dispatch
    showRefineRange(view, { from: 0, to: 16 })
    expect(dispatches).toBe(0)
    showRefineRange(view, { from: 0, to: 10 })
    expect(dispatches).toBe(1)
    view.destroy()
  })
})
