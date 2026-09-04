import type { EditorState, StateCommand } from '@codemirror/state'
import type { KeyBinding } from '@codemirror/view'

/**
 * WAB-122 — Cmd/Ctrl+L "toggle checkbox" (Obsidian convention).
 *
 * For every line touched by the selection:
 *   - plain text            → `- [ ] text`   (indentation kept)
 *   - `- item` / `1. item`  → `- [ ] item` / `1. [ ] item`
 *   - `- [ ] item`          → `- [x] item`   (and back)
 * With a multi-line selection, lines that lack a marker get one; only when
 * every line already is a task does the command flip their checked state
 * (all checked → all unchecked, otherwise → all checked).
 *
 * The inserted marker is exactly `- [ ] ` — lezer's GFM TaskList only
 * recognises `[ ]` when a space follows the bracket, so the trailing space is
 * what makes an empty line render as a checkbox immediately.
 */

// indent, list prefix (bullet or ordered), optional task marker, rest.
const LINE_RE = /^(\s*)(?:([-*+]|\d+[.)])[ \t]+)?(?:\[([ xX])\][ \t]?)?(.*)$/

type ParsedLine = {
  indent: string
  bullet: string | undefined
  task: string | undefined
  rest: string
}

function parseLine(text: string): ParsedLine {
  const m = LINE_RE.exec(text)!
  const bullet = m[2]
  // A task marker only counts on a list item (`[ ] foo` without a bullet is plain text).
  const task = bullet !== undefined ? m[3] : undefined
  const rest = bullet !== undefined || m[3] === undefined ? m[4] : `[${m[3]}] ${m[4]}`
  return { indent: m[1], bullet, task, rest }
}

function selectedLineNumbers(state: EditorState): number[] {
  const seen = new Set<number>()
  for (const range of state.selection.ranges) {
    const first = state.doc.lineAt(range.from).number
    // A selection ending exactly at a line start does not include that line.
    const lastPos = range.to > range.from ? range.to - 1 : range.to
    const last = state.doc.lineAt(Math.max(lastPos, range.from)).number
    for (let n = first; n <= last; n++) seen.add(n)
  }
  return [...seen].sort((a, b) => a - b)
}

export const toggleTaskListItem: StateCommand = ({ state, dispatch }) => {
  if (state.readOnly) return false
  const lines = selectedLineNumbers(state).map((n) => state.doc.line(n))
  const parsed = lines.map((line) => parseLine(line.text))
  const allTasks = parsed.every((p) => p.task !== undefined)
  const allChecked = allTasks && parsed.every((p) => /[xX]/.test(p.task!))

  const changes: { from: number; to: number; insert: string }[] = []
  lines.forEach((line, i) => {
    const p = parsed[i]
    if (p.task !== undefined) {
      if (!allTasks) return // adding markers elsewhere; leave existing tasks alone
      const bracket = line.text.indexOf('[', p.indent.length + p.bullet!.length)
      changes.push({
        from: line.from + bracket + 1,
        to: line.from + bracket + 2,
        insert: allChecked ? ' ' : 'x',
      })
      return
    }
    if (p.bullet !== undefined) {
      // Insert right after the bullet's trailing whitespace.
      const afterBullet = line.from + line.text.length - p.rest.length
      changes.push({ from: afterBullet, to: afterBullet, insert: '[ ] ' })
      return
    }
    const at = line.from + p.indent.length
    changes.push({ from: at, to: at, insert: '- [ ] ' })
  })

  if (changes.length === 0) return false
  const changeSet = state.changes(changes)
  dispatch(
    state.update({
      changes: changeSet,
      // assoc 1: a cursor sitting exactly where the marker is inserted lands after it.
      selection: state.selection.map(changeSet, 1),
      scrollIntoView: true,
      userEvent: 'input',
    }),
  )
  return true
}

export const taskListKeymap: readonly KeyBinding[] = [{ key: 'Mod-l', run: toggleTaskListItem }]
