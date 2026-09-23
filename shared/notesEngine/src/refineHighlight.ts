// WAB-248: while a refine runs, the text it is working on shimmers in place —
// the whole note, or just the highlighted selection. A mark decoration (styled
// as skeleton bars in refine.css) instead of an overlay, so the rest of the
// note stays readable and the animation sits exactly on the text being
// rewritten. The range follows edits, so a note that changes underneath keeps
// the right span lit.
import { StateEffect, StateField } from '@codemirror/state'
import { Decoration, EditorView, type DecorationSet } from '@codemirror/view'

/** Light up this range (null clears it). */
export const setRefineRange = StateEffect.define<{ from: number; to: number } | null>()

const refining = Decoration.mark({ class: 'cm-refining' })

const refineField = StateField.define<DecorationSet>({
  create: () => Decoration.none,
  update(decorations, tr) {
    let next = decorations.map(tr.changes)
    for (const effect of tr.effects) {
      if (!effect.is(setRefineRange)) continue
      const range = effect.value
      const to = range ? Math.min(range.to, tr.state.doc.length) : 0
      next = range && to > range.from ? Decoration.set([refining.range(range.from, to)]) : Decoration.none
    }
    return next
  },
  provide: (field) => EditorView.decorations.from(field),
})

export const refineHighlight = () => refineField

/** The range currently shimmering, if any. */
export function refineRangeOf(view: EditorView): { from: number; to: number } | null {
  let found: { from: number; to: number } | null = null
  view.state.field(refineField).between(0, view.state.doc.length, (from, to) => { found = { from, to } })
  return found
}

/**
 * Set (or clear) the shimmering range on this editor. A range that is already
 * lit is left alone — re-setting it would restart the CSS animation, and the
 * screens call this whenever the refine's state changes.
 */
export function showRefineRange(view: EditorView, range: { from: number; to: number } | null): void {
  const current = refineRangeOf(view)
  if (current?.from === range?.from && current?.to === range?.to) return
  view.dispatch({ effects: setRefineRange.of(range) })
}
