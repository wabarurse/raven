import { RangeSetBuilder, StateEffect } from '@codemirror/state'
import type { EditorState, Extension, Line } from '@codemirror/state'
import { Decoration, EditorView, ViewPlugin } from '@codemirror/view'
import type { DecorationSet, ViewUpdate } from '@codemirror/view'

// --- Hanging indent for wrapped list items (WAB-229) ------------------------
// A bullet whose text soft-wraps used to continue at the left edge, under the
// marker. Now every wrapped row starts where the item's text starts, as in
// Obsidian / Notion / Google Docs:
//
//     •  first the quick brown fox jumps over the lazy dog and keeps running
//        across the field until the sun goes down
//        •  nested item wraps under its own text, not under the outer bullet
//
// The indent is a per-line `padding-left` + negative `text-indent` equal to
// the rendered width of the list markup (leading indent, marker, task box and
// the space after them). That width is MEASURED from the DOM rather than
// computed: the notes font is proportional, and strata-editor shows the raw
// `- ` / `1. ` / `[ ]` on the cursor's line but replaces it with widgets on
// every other line, so the same prefix has two widths and a line's width
// changes as the cursor moves onto or off it. Measured widths are cached per
// (prefix, on-cursor-line) so lines that scroll in or are typed into are
// aligned before their own measurement lands.

// Leading indent, a list marker (`-`, `*`, `+`, `1.`, `1)`), optional task box,
// and the whitespace after them. Anchored to lines that carry text after the
// markup — an empty item has nothing to wrap.
const LIST_PREFIX = /^[ \t]*(?:[-+*]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?/

/** Number of leading characters a wrapped row aligns after; 0 when the line is not a list item with text. */
export function listPrefixLength(text: string): number {
  const match = LIST_PREFIX.exec(text)
  return match && match[0].length < text.length ? match[0].length : 0
}

/** `hang`: rendered width of the prefix in px. `pad`: the line's own padding-left before we add to it. */
export type HangingIndent = { hang: number; pad: number }

/** Cache key: the same prefix renders at different widths on and off the cursor line. */
export function renderKey(prefix: string, onCursorLine: boolean): string {
  return (onCursorLine ? 'cursor:' : 'widget:') + prefix
}

const px = (n: number) => `${Math.round(n * 100) / 100}px`

/**
 * Line decorations for every list item in `ranges` whose prefix width is
 * known. `applied` (optional) receives `line.from → indent` for what was
 * decorated, so the next measurement can subtract it from the computed
 * padding again.
 */
export function buildHangingIndents(
  state: EditorState,
  ranges: readonly { from: number; to: number }[],
  widths: ReadonlyMap<string, HangingIndent>,
  applied?: Map<number, HangingIndent>,
): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>()
  const cursorLine = state.doc.lineAt(state.selection.main.head).number
  let last = -1
  for (const { from, to } of ranges) {
    for (let pos = from; pos <= to; ) {
      const line = state.doc.lineAt(pos)
      pos = line.to + 1
      if (line.number <= last) continue
      last = line.number
      const len = listPrefixLength(line.text)
      if (!len) continue
      const indent = widths.get(renderKey(line.text.slice(0, len), line.number === cursorLine))
      if (!indent || indent.hang <= 0) continue
      applied?.set(line.from, indent)
      builder.add(
        line.from,
        line.from,
        Decoration.line({
          class: 'cm-list-hanging',
          attributes: { style: `padding-left:${px(indent.pad + indent.hang)};text-indent:-${px(indent.hang)}` },
        }),
      )
    }
  }
  return builder.finish()
}

// Width of the rendered prefix (start of line → end of the markup) and the
// line's base padding. Both are independent of the indent already applied:
// text-indent moves the first row left by exactly what padding moved it right,
// so the two boundary positions shift together and the difference is stable.
function measureLine(view: EditorView, line: Line, len: number, appliedHang: number): HangingIndent | null {
  const start = view.coordsAtPos(line.from, 1)
  const end = view.coordsAtPos(line.from + len, -1)
  if (!start || !end) return null
  const hang = end.left - start.left
  if (!(hang > 0)) return null
  const node = view.domAtPos(line.from).node
  const element = (node.nodeType === 1 ? (node as Element) : node.parentElement)?.closest('.cm-line')
  if (!element) return null
  const pad = (parseFloat(getComputedStyle(element).paddingLeft) || 0) - appliedHang
  return { hang, pad: Math.max(0, pad) }
}

/** Marks the transaction that re-renders after a measurement changed a cached width. */
export const hangingIndentMeasured = StateEffect.define<null>()

const differs = (a: HangingIndent | undefined, b: HangingIndent) => !a || Math.abs(a.hang - b.hang) > 0.5 || Math.abs(a.pad - b.pad) > 0.5

class HangingIndentPlugin {
  decorations: DecorationSet
  private readonly widths = new Map<string, HangingIndent>()
  private applied = new Map<number, HangingIndent>()
  private scheduled = false
  private destroyed = false
  private readonly measureRequest = {
    read: (view: EditorView) => this.read(view),
    write: (dirty: boolean, view: EditorView) => this.write(dirty, view),
  }

  constructor(view: EditorView) {
    this.decorations = this.build(view)
    view.requestMeasure(this.measureRequest)
  }

  // Every update can change what is visible, which line holds the cursor,
  // or the geometry (font load, resize, mode switch), so rebuild from the
  // cache and re-measure after each one. Both walk only the visible lines.
  update(update: ViewUpdate): void {
    this.decorations = this.build(update.view)
    update.view.requestMeasure(this.measureRequest)
  }

  destroy(): void {
    this.destroyed = true
  }

  private build(view: EditorView): DecorationSet {
    this.applied = new Map()
    return buildHangingIndents(view.state, view.visibleRanges, this.widths, this.applied)
  }

  // DOM read phase: measure each visible list line; report whether a cached
  // width changed (first sighting, cursor moved onto the line, font change…).
  private read(view: EditorView): boolean {
    const { state } = view
    const cursorLine = state.doc.lineAt(state.selection.main.head).number
    let dirty = false
    let last = -1
    for (const { from, to } of view.visibleRanges) {
      for (let pos = from; pos <= to; ) {
        const line = state.doc.lineAt(pos)
        pos = line.to + 1
        if (line.number <= last) continue
        last = line.number
        const len = listPrefixLength(line.text)
        if (!len) continue
        const measured = measureLine(view, line, len, this.applied.get(line.from)?.hang ?? 0)
        if (!measured) continue
        const key = renderKey(line.text.slice(0, len), line.number === cursorLine)
        if (differs(this.widths.get(key), measured)) {
          this.widths.set(key, measured)
          dirty = true
        }
      }
    }
    return dirty
  }

  // The write phase still runs inside the view's update cycle, where dispatch
  // throws; re-render on the next microtask instead. Converges: the second
  // measurement of a decorated line yields the same width (see measureLine).
  private write(dirty: boolean, view: EditorView): void {
    if (!dirty || this.scheduled) return
    this.scheduled = true
    void Promise.resolve().then(() => {
      this.scheduled = false
      if (!this.destroyed) view.dispatch({ effects: hangingIndentMeasured.of(null) })
    })
  }
}

// WAB-241: `text-indent` is inherited, and strata's `•` / `1.` widgets are
// inline-blocks, so each one re-applied the line's negative indent to its own
// first row and drew the glyph `hang` px left of its box — past the text
// column's edge, and further the deeper the item. Descendants get their own 0.
const hangingIndentTheme = EditorView.baseTheme({
  '.cm-line.cm-list-hanging *': { textIndent: '0' },
})

/** Wrapped rows of a list item start under the item's text instead of under its marker. */
export function listHangingIndent(): Extension {
  return [hangingIndentTheme, ViewPlugin.fromClass(HangingIndentPlugin, { decorations: (plugin) => plugin.decorations })]
}
