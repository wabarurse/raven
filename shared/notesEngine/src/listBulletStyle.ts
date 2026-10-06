import { syntaxTree } from '@codemirror/language'
import { RangeSetBuilder } from '@codemirror/state'
import type { EditorState, Extension } from '@codemirror/state'
import { Decoration, EditorView, ViewPlugin } from '@codemirror/view'
import type { DecorationSet, ViewUpdate } from '@codemirror/view'

// --- Alternating bullets -----------------------------------------------------
// strata-editor draws the same solid `•` at every nesting level. Here the
// bullet alternates with depth, as in Obsidian / Google Docs:
//
//     •  top level            solid
//         ◦  one tab in       hollow
//             •  two tabs in  solid
//
// Depth is the number of lists the item sits inside (bulleted or numbered),
// read from the syntax tree rather than from the leading whitespace, so a
// two-space nest and a four-space nest count the same. Lines at an odd depth
// get a class; the theme below turns strata's `•` widget on those lines into
// an outline of the same glyph, which keeps its size, position and width.

const LISTS = new Set(['BulletList', 'OrderedList'])
const hollow = Decoration.line({ class: 'cm-list-hollow' })

/** Line decorations for every bullet in `ranges` that sits at an odd nesting depth. */
export function buildHollowBullets(state: EditorState, ranges: readonly { from: number; to: number }[]): DecorationSet {
  const builder = new RangeSetBuilder<Decoration>()
  const tree = syntaxTree(state)
  let last = -1
  for (const { from, to } of ranges) {
    const lists: string[] = []
    tree.iterate({
      from,
      to,
      enter(node) {
        if (LISTS.has(node.name)) lists.push(node.name)
        if (node.name !== 'ListMark' || lists[lists.length - 1] !== 'BulletList' || lists.length % 2) return
        const line = state.doc.lineAt(node.from)
        if (line.from <= last) return
        last = line.from
        builder.add(line.from, line.from, hollow)
      },
      leave(node) {
        if (LISTS.has(node.name)) lists.pop()
      },
    })
  }
  return builder.finish()
}

class AlternatingBulletsPlugin {
  decorations: DecorationSet

  constructor(view: EditorView) {
    this.decorations = buildHollowBullets(view.state, view.visibleRanges)
  }

  update(update: ViewUpdate): void {
    if (update.docChanged || update.viewportChanged || syntaxTree(update.startState) !== syntaxTree(update.state)) {
      this.decorations = buildHollowBullets(update.state, update.view.visibleRanges)
    }
  }
}

const alternatingBulletsTheme = EditorView.baseTheme({
  '.cm-list-hollow .cm-list-bullet': {
    color: 'transparent',
    '-webkit-text-stroke': '1px var(--syntax-list-marker)',
  },
})

/** Bullets alternate solid / hollow with nesting depth: top level solid, one level in hollow, and so on. */
export function alternatingBullets(): Extension {
  return [alternatingBulletsTheme, ViewPlugin.fromClass(AlternatingBulletsPlugin, { decorations: (plugin) => plugin.decorations })]
}
