// CodeMirror-driven expectations for the editor ports of phase 4 (plan §6 P4): the formatting
// commands, the task shortcut, list indentation, Enter / Backspace in markup, the code-fence
// helpers, alternating bullets and the hanging-indent prefix. Each case is a document with the
// selection written into it — `¦` a caret, `⟦` the anchor and `⟧` the head of a range — and the
// expectation is the document CodeMirror leaves, written the same way.
import { EditorSelection, EditorState, type StateCommand } from '@codemirror/state'
import { deleteCharBackward, insertNewlineAndIndent } from '@codemirror/commands'
import { ensureSyntaxTree, indentUnit } from '@codemirror/language'
import { deleteMarkupBackward, insertNewlineContinueMarkup, markdown, markdownLanguage } from '@codemirror/lang-markdown'
import type { EditorView } from '@codemirror/view'
import { exitCodeBlock, maybeAutoCloseFence } from '../../shared/notesEngine/src/editorExtensions'
import { formattingCommands } from '../../shared/notesEngine/src/formattingCommands'
import { buildHollowBullets } from '../../shared/notesEngine/src/listBulletStyle'
import { listPrefixLength } from '../../shared/notesEngine/src/listHangingIndent'
import { INDENT_UNIT, dedentListItem, indentListItemOrInsertTab, isListLine } from '../../shared/notesEngine/src/listIndentExtension'
import { toggleTaskListItem } from '../../shared/notesEngine/src/taskListShortcut'

const CARET = '¦', ANCHOR = '⟦', HEAD = '⟧'

function parse(marked: string): { doc: string; anchor: number; head: number } {
  const caret = marked.indexOf(CARET)
  if (caret >= 0) return { doc: marked.replace(CARET, ''), anchor: caret, head: caret }
  const a = marked.indexOf(ANCHOR), h = marked.indexOf(HEAD)
  if (a < 0 || h < 0) throw new Error(`no selection in ${JSON.stringify(marked)}`)
  const doc = marked.replace(ANCHOR, '').replace(HEAD, '')
  return a < h ? { doc, anchor: a, head: h - 1 } : { doc, anchor: a - 1, head: h }
}

function render(state: EditorState): string {
  const doc = state.doc.toString()
  const { anchor, head } = state.selection.main
  if (anchor === head) return doc.slice(0, head) + CARET + doc.slice(head)
  const marks: [number, string][] = anchor < head ? [[anchor, ANCHOR], [head, HEAD]] : [[head, HEAD], [anchor, ANCHOR]]
  return doc.slice(0, marks[0][0]) + marks[0][1] + doc.slice(marks[0][0], marks[1][0]) + marks[1][1] + doc.slice(marks[1][0])
}

// The same language the desktop editor parses with (strata-editor: `markdown({ base: markdownLanguage })`)
// and the indent unit `listIndentKeymap()` publishes.
const extensions = [markdown({ base: markdownLanguage }), indentUnit.of(INDENT_UNIT)]

function create(marked: string): EditorState {
  const { doc, anchor, head } = parse(marked)
  const state = EditorState.create({ doc, selection: EditorSelection.single(anchor, head), extensions })
  ensureSyntaxTree(state, doc.length, 5000)
  return state
}

/** Runs the first command that applies, as a keymap does. */
function run(marked: string, ...commands: StateCommand[]): string {
  let state = create(marked)
  for (const command of commands) if (command({ state, dispatch: (tr) => { state = tr.state } })) break
  return render(state)
}

/** The two fence helpers take a view and only use its state and `dispatch`. */
function runOnView(marked: string, command: (view: EditorView) => unknown): string {
  let state = create(marked)
  const view = { get state() { return state }, dispatch(spec: Parameters<EditorState['update']>[0]) { state = state.update(spec).state } }
  command(view as unknown as EditorView)
  return render(state)
}

type Cases = {
  format: { command: keyof typeof formattingCommands; docs: string[] }[]
  task: string[]
  indent: string[]
  dedent: string[]
  enter: string[]
  backspace: string[]
  exitCodeBlock: string[]
  autoCloseFence: string[]
  hollowBullets: string[]
  listPrefix: string[]
}

export function editor(cases: Cases): unknown {
  const each = (docs: string[], result: (doc: string) => unknown) => docs.map((doc) => ({ doc, result: result(doc) }))
  return {
    indentUnit: INDENT_UNIT,
    format: cases.format.map(({ command, docs }) => ({ command, cases: each(docs, (doc) => run(doc, formattingCommands[command])) })),
    task: each(cases.task, (doc) => run(doc, toggleTaskListItem)),
    indent: each(cases.indent, (doc) => run(doc, indentListItemOrInsertTab)),
    dedent: each(cases.dedent, (doc) => run(doc, dedentListItem)),
    enter: each(cases.enter, (doc) => run(doc, insertNewlineContinueMarkup, insertNewlineAndIndent)),
    backspace: each(cases.backspace, (doc) => run(doc, deleteMarkupBackward, deleteCharBackward)),
    exitCodeBlock: each(cases.exitCodeBlock, (doc) => runOnView(doc, exitCodeBlock)),
    autoCloseFence: each(cases.autoCloseFence, (doc) => runOnView(doc, maybeAutoCloseFence)),
    // 0-based numbers of the lines whose bullet is hollow.
    hollowBullets: each(cases.hollowBullets, (doc) => {
      const state = create(`${CARET}${doc}`)
      const lines: number[] = []
      for (const cursor = buildHollowBullets(state, [{ from: 0, to: state.doc.length }]).iter(); cursor.value; cursor.next()) lines.push(state.doc.lineAt(cursor.from).number - 1)
      return lines
    }),
    listPrefix: cases.listPrefix.map((line) => ({ line, length: listPrefixLength(line), isListLine: isListLine(line) })),
  }
}
