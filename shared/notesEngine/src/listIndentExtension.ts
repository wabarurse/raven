import { EditorSelection, Prec } from '@codemirror/state'
import type { ChangeSpec, EditorState, Line, StateCommand, Transaction } from '@codemirror/state'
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
): void {
  if (!spec.changes.empty) {
    dispatch(state.update(spec, { scrollIntoView: true, userEvent: 'input.indent' }))
  }
}

/**
 * Tab: indent list lines (or every line of a multi-line selection) by one
 * indent unit; on a plain single-line cursor/selection insert the unit instead.
 */
export const indentListItemOrInsertTab: StateCommand = ({ state, dispatch }) => {
  const unit = INDENT_UNIT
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
  dispatch(state.update(spec, { scrollIntoView: true, userEvent: 'input.indent' }))
  return true
}

/**
 * Shift-Tab: remove one indent unit (or a single leading tab, or whatever
 * shorter run of leading spaces exists) from every line in the selection.
 */
export const dedentListItem: StateCommand = ({ state, dispatch }) => {
  const unit = INDENT_UNIT
  const spec = changeSelectedLines(state, (line, changes) => {
    const leading = /^[ \t]*/.exec(line.text)![0]
    if (!leading) return
    let remove: number
    if (leading[0] === '\t') remove = 1
    else {
      const spaces = /^ */.exec(leading)![0].length
      remove = Math.min(spaces, unit.length)
    }
    if (remove > 0) changes.push({ from: line.from, to: line.from + remove })
  })
  dispatchIfChanged(state, dispatch, spec)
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
