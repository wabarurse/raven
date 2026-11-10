// Numbered lists look like Google Docs by nesting depth: `1.` at the top
// level, `a.` one level in, `i.` two levels in, then `1.` again, and so on.
//
// The markdown keeps plain digits (`a.` / `i.` are not CommonMark list
// markers, so writing them would turn the items into paragraphs for every
// other renderer and for our own parser). strata-editor already replaces an
// ordered `ListMark` with a `.cm-list-number` widget showing the raw `2.` on
// every line but the cursor's; this plugin, at higher precedence, replaces the
// same range with the depth-styled label instead (`2.` → `b.`). The cursor's
// line keeps showing the editable source, exactly as strata does for bullets
// and numbers. Depth counts every enclosing list (bulleted or numbered),
// read from the syntax tree, like listBulletStyle.ts.

import { syntaxTree } from '@codemirror/language'
import { Prec, RangeSetBuilder } from '@codemirror/state'
import type { EditorState, Extension } from '@codemirror/state'
import { Decoration, ViewPlugin, WidgetType } from '@codemirror/view'
import type { DecorationSet, EditorView, ViewUpdate } from '@codemirror/view'
import { modeField } from 'strata-editor'

/** strata's editor mode; `live` on a bare state without strata (unit tests). */
const modeOf = (state: EditorState): string => state.field(modeField, false) ?? 'live'

const LISTS = new Set(['BulletList', 'OrderedList'])
const ORDERED_MARK = /^(\d{1,9})([.)])$/

export type ListNumberStyle = 'decimal' | 'alpha' | 'roman'

/** Style of an ordered list nested `depth` lists deep (1 = top level). */
export function numberStyleForDepth(depth: number): ListNumberStyle {
  return (['decimal', 'alpha', 'roman'] as const)[(Math.max(1, depth) - 1) % 3]
}

/** 1 → a, 26 → z, 27 → aa (spreadsheet columns, as Google Docs does). */
export function toAlpha(n: number): string {
  let out = ''
  for (let v = Math.max(1, n); v > 0; v = Math.floor((v - 1) / 26)) out = String.fromCharCode(97 + ((v - 1) % 26)) + out
  return out
}

const ROMAN: [number, string][] = [[1000, 'm'], [900, 'cm'], [500, 'd'], [400, 'cd'], [100, 'c'], [90, 'xc'], [50, 'l'], [40, 'xl'], [10, 'x'], [9, 'ix'], [5, 'v'], [4, 'iv'], [1, 'i']]

/** Lower-case roman numeral; falls back to digits beyond 3999. */
export function toRoman(n: number): string {
  if (n < 1 || n > 3999) return String(n)
  let out = ''
  for (const [value, digits] of ROMAN) for (; n >= value; n -= value) out += digits
  return out
}

/** The displayed marker for source marker `mark` (e.g. `2.`) at `depth`; null when it shows as-is. */
export function displayMarker(mark: string, depth: number): string | null {
  const m = ORDERED_MARK.exec(mark)
  if (!m) return null
  const style = numberStyleForDepth(depth)
  if (style === 'decimal') return null
  const n = Number(m[1])
  return (style === 'alpha' ? toAlpha(n) : toRoman(n)) + m[2]
}

class ListNumberWidget extends WidgetType {
  constructor(readonly label: string) { super() }
  toDOM(): HTMLElement {
    const span = document.createElement('span')
    span.className = 'cm-list-number'
    span.textContent = this.label
    return span
  }
  eq(other: ListNumberWidget): boolean { return other.label === this.label }
}

/** Replacements for nested ordered markers in `ranges`, skipping the line `cursorLine` (1-based; -1 for none). */
export function buildListNumberDecorations(state: EditorState, ranges: readonly { from: number; to: number }[], cursorLine: number): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>()
  const tree = syntaxTree(state)
  let last = -1
  for (const { from, to } of ranges) {
    let depth = 0
    tree.iterate({
      from,
      to,
      enter(node) {
        if (LISTS.has(node.name)) depth++
        if (node.name !== 'ListMark' || node.from <= last) return
        const label = displayMarker(state.sliceDoc(node.from, node.to), depth)
        if (!label || state.doc.lineAt(node.from).number === cursorLine) return
        last = node.from
        builder.add(node.from, node.to, Decoration.replace({ widget: new ListNumberWidget(label) }))
      },
      leave(node) {
        if (LISTS.has(node.name)) depth--
      },
    })
  }
  return builder.finish()
}

function cursorLineOf(state: EditorState): number {
  if (modeOf(state) === 'read') return -1
  return state.doc.lineAt(state.selection.main.head).number
}

class ListNumberPlugin {
  decorations: DecorationSet
  private cursorLine: number

  constructor(view: EditorView) {
    this.cursorLine = cursorLineOf(view.state)
    this.decorations = this.build(view)
  }

  private build(view: EditorView): DecorationSet {
    if (modeOf(view.state) === 'source') return Decoration.none
    return buildListNumberDecorations(view.state, view.visibleRanges, this.cursorLine)
  }

  update(update: ViewUpdate): void {
    const cursorLine = cursorLineOf(update.state)
    const modeChanged = modeOf(update.startState) !== modeOf(update.state)
    if (update.docChanged || update.viewportChanged || modeChanged || cursorLine !== this.cursorLine || syntaxTree(update.startState) !== syntaxTree(update.state)) {
      this.cursorLine = cursorLine
      this.decorations = this.build(update.view)
    }
  }
}

/** Nested numbered items display `a.` / `i.` by depth; the source keeps digits. */
export function orderedListMarkers(): Extension {
  return Prec.high(ViewPlugin.fromClass(ListNumberPlugin, { decorations: (plugin) => plugin.decorations }))
}
