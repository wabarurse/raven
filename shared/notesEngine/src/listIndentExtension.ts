import { EditorSelection, Prec } from '@codemirror/state'
import type { ChangeSpec, EditorState, Line, StateCommand, Text, Transaction } from '@codemirror/state'
import { keymap } from '@codemirror/view'
import { indentUnit } from '@codemirror/language'

// --- Tab / Shift-Tab list indentation (WAB-44) ------------------------------
// strata-editor binds no Tab key, so the browser default moved focus out of
// the editor. This gives Tab the Obsidian / Google Docs behaviour:
//   - on a list line (`- `, `* `, `+ `, `1. `, `1) `, incl. `- [ ]` tasks) the
//     whole line is indented by one indent unit → the bullet nests one level
//   - on any other line the indent unit is inserted at the cursor
//   - Shift-Tab removes one indent unit from the line (un-nests)
//   - with a multi-line selection every selected line is (un)indented
// Both commands always return true so Tab never leaves the editor.
//
// WAB-227: the indent unit is four spaces. It is a constant rather than a
// read of CodeMirror's `indentUnit` facet (default two spaces) so the commands
// behave the same wherever they run; `listIndentKeymap()` also publishes it as
// the editor's `indentUnit` so CodeMirror's own indentation agrees.
//
// Numbered lists demote like Google Docs: nesting `2. b` under `1. a` makes it
// the first item of a new sub-list (`    1. b`, displayed `a.` — see
// the deleted Svelte UI's src/lib/editor/orderedListMarkers.ts) instead of carrying `2.`
// along, and the items left behind close the gap (`3.` → `2.`). Shift-Tab
// does the reverse: the promoted item continues the outer list's numbering
// and the sub-items below it restart under it. The source stays CommonMark
// (digits only); the a./i. look is purely a rendering of depth.

/** One indentation level, as inserted by Tab and removed by Shift-Tab. */
export const INDENT_UNIT = '    '

// A list marker followed by whitespace or end of line. `---` (thematic break)
// and `-5` (negative number) are deliberately not matched.
const LIST_LINE = /^\s*(?:[-+*]|\d{1,9}[.)])(?:\s|$)/

export function isListLine(text: string): boolean {
  return LIST_LINE.test(text)
}

// Apply `f` once per line touched by each selection range and map the
// selection through the resulting changes (same shape as CodeMirror's own
// changeBySelectedLine, which is not exported).
function changeSelectedLines(
  state: EditorState,
  f: (line: Line, changes: ChangeSpec[]) => void,
) {
  return state.changeByRange((range) => {
    const specs: ChangeSpec[] = []
    let lastLine = -1
    for (let pos = range.from; pos <= range.to; ) {
      const line = state.doc.lineAt(pos)
      if (line.number > lastLine) {
        f(line, specs)
        lastLine = line.number
      }
      pos = line.to + 1
    }
    const changes = state.changes(specs)
    return {
      changes,
      range: EditorSelection.range(
        changes.mapPos(range.anchor, 1),
        changes.mapPos(range.head, 1),
      ),
    }
  })
}

function dispatchIfChanged(
  state: EditorState,
  dispatch: (tr: Transaction) => void,
  spec: ReturnType<typeof changeSelectedLines>,
  moved: readonly number[],
): void {
  if (!spec.changes.empty) {
    dispatch(withRenumbering(state, state.update(spec, { scrollIntoView: true, userEvent: 'input.indent' }), moved))
  }
}

// --- Renumbering after a (de)indent -----------------------------------------
// Line based rather than syntax-tree based so it works on a bare EditorState
// and on documents whose tree is not fully parsed yet. Indenting never adds
// or removes lines, so line numbers are the same before and after.

const ORDERED_LINE = /^([ \t]*)(\d{1,9})([.)])(?=\s|$)/

type Row = { indent: number; ordered: { num: number; delim: string; from: number; len: number } | null; blank: boolean }

function indentWidth(ws: string): number {
  let w = 0
  for (const ch of ws) w += ch === '\t' ? 4 : 1
  return w
}

function readRow(text: string): Row {
  const ws = /^[ \t]*/.exec(text)![0]
  const m = ORDERED_LINE.exec(text)
  return {
    indent: indentWidth(ws),
    blank: ws.length === text.length,
    ordered: m ? { num: Number(m[2]), delim: m[3], from: m[1].length, len: m[2].length } : null,
  }
}

/**
 * Renumber the ordered lists touched by (de)indenting the 1-based `moved`
 * lines of `doc`, given each moved line's indent before the change.
 * Returns the number edits (same coordinate space as `doc`).
 */
export function renumberOrderedLists(doc: Text, moved: readonly { line: number; oldIndent: number }[]): ChangeSpec[] {
  const rows = new Map<number, Row>()
  const row = (n: number): Row => {
    let r = rows.get(n)
    if (!r) rows.set(n, (r = readRow(doc.line(n).text)))
    return r
  }
  const original = new Map<number, number>()
  const movedSet = new Set(moved.map((m) => m.line))

  // The sibling of `n` at the same indent: the item lines of its list, skipping
  // blank lines and anything indented deeper (children, continuations).
  const isSibling = (r: Row, at: Row) => r.indent === at.indent && r.ordered !== null && r.ordered.delim === at.ordered!.delim
  const runStart = (n: number): number => {
    const at = row(n)
    let start = n
    for (let k = n - 1; k >= 1; k--) {
      const r = row(k)
      if (r.blank || r.indent > at.indent) continue
      if (!isSibling(r, at)) break
      start = k
    }
    return start
  }
  const setNum = (n: number, num: number) => {
    const o = row(n).ordered!
    if (!original.has(n)) original.set(n, o.num)
    o.num = num
  }
  // Number the run starting at `start` consecutively; `restart` begins at 1,
  // otherwise the first item keeps its number (a list may start at 5).
  const renumberRun = (start: number, restart: boolean) => {
    const at = row(start)
    let next = restart ? 1 : at.ordered!.num
    for (let k = start; k <= doc.lines; k++) {
      const r = row(k)
      if (k !== start && (r.blank || r.indent > at.indent)) continue
      if (k !== start && !isSibling(r, at)) break
      setNum(k, next++)
    }
  }

  for (const { line, oldIndent } of [...moved].sort((a, b) => a.line - b.line)) {
    const r = row(line)
    if (!r.ordered) continue
    // The list the item joined: first item of a fresh sub-list starts at 1.
    const start = runStart(line)
    renumberRun(start, start === line)
    // The list it left: the items after it at its old depth close the gap
    // (demote) or, when it was promoted out from above them, restart.
    for (let k = line + 1; k <= doc.lines; k++) {
      const s = row(k)
      if (s.blank || s.indent > oldIndent) continue
      if (s.indent === oldIndent && s.ordered && !movedSet.has(k)) {
        const sStart = runStart(k)
        renumberRun(sStart, sStart === k)
      }
      break
    }
  }

  const changes: ChangeSpec[] = []
  for (const [n, before] of original) {
    const o = row(n).ordered!
    if (o.num === before) continue
    const from = doc.line(n).from + o.from
    changes.push({ from, to: from + o.len, insert: String(o.num) })
  }
  return changes
}

/** Fold the renumbering of the lists `moved` lines belong to into the indent transaction `tr`. */
function withRenumbering(state: EditorState, tr: Transaction, moved: readonly number[]): Transaction {
  if (!moved.length || tr.changes.empty) return tr
  const lines = moved.map((n) => ({ line: n, oldIndent: indentWidth(/^[ \t]*/.exec(state.doc.line(n).text)![0]) }))
  const specs = renumberOrderedLists(tr.state.doc, lines)
  if (!specs.length) return tr
  const renumber = tr.state.changes(specs)
  return state.update({
    changes: tr.changes.compose(renumber),
    selection: tr.newSelection.map(renumber, 1),
    scrollIntoView: true,
    userEvent: 'input.indent',
  })
}

/**
 * Tab: indent list lines (or every line of a multi-line selection) by one
 * indent unit; on a plain single-line cursor/selection insert the unit instead.
 */
export const indentListItemOrInsertTab: StateCommand = ({ state, dispatch }) => {
  const unit = INDENT_UNIT
  const moved: number[] = []
  const spec = state.changeByRange((range) => {
    const fromLine = state.doc.lineAt(range.from)
    const toLine = state.doc.lineAt(range.to)
    const multiLine = fromLine.number !== toLine.number

    if (!multiLine && !isListLine(fromLine.text)) {
      // Plain text: behave like a normal editor tab — replace the selection
      // with the indent unit and put the cursor after it.
      return {
        changes: { from: range.from, to: range.to, insert: unit },
        range: EditorSelection.cursor(range.from + unit.length),
      }
    }

    const specs: ChangeSpec[] = []
    for (let n = fromLine.number; n <= toLine.number; n++) {
      specs.push({ from: state.doc.line(n).from, insert: unit })
      moved.push(n)
    }
    const changes = state.changes(specs)
    return {
      changes,
      range: EditorSelection.range(
        changes.mapPos(range.anchor, 1),
        changes.mapPos(range.head, 1),
      ),
    }
  })
  dispatch(withRenumbering(state, state.update(spec, { scrollIntoView: true, userEvent: 'input.indent' }), moved))
  return true
}

/**
 * Shift-Tab: remove one indent unit (or a single leading tab, or whatever
 * shorter run of leading spaces exists) from every line in the selection.
 */
export const dedentListItem: StateCommand = ({ state, dispatch }) => {
  const unit = INDENT_UNIT
  const moved: number[] = []
  const spec = changeSelectedLines(state, (line, changes) => {
    const leading = /^[ \t]*/.exec(line.text)![0]
    if (!leading) return
    let remove: number
    if (leading[0] === '\t') remove = 1
    else {
      const spaces = /^ */.exec(leading)![0].length
      remove = Math.min(spaces, unit.length)
    }
    if (remove > 0) {
      changes.push({ from: line.from, to: line.from + remove })
      moved.push(line.number)
    }
  })
  dispatchIfChanged(state, dispatch, spec, moved)
  return true
}

/**
 * Keymap extension: Tab → indent/nest, Shift-Tab → dedent/un-nest. Also sets
 * the editor's indent unit to four spaces (WAB-227).
 */
export function listIndentKeymap() {
  return [
    Prec.high(
      keymap.of([
        { key: 'Tab', run: indentListItemOrInsertTab },
        { key: 'Shift-Tab', run: dedentListItem },
      ]),
    ),
    indentUnit.of(INDENT_UNIT),
  ]
}
