// Bullets alternate solid / hollow with nesting depth. The depth → class
// mapping is asserted here on a real EditorView (jsdom); what the hollow
// bullet looks like is asserted in the deleted desktop e2e suite's list-bullet-style.spec.ts.
import { afterEach, describe, expect, it } from 'vitest'
import { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { alternatingBullets, buildHollowBullets } from './listBulletStyle'

const md = () => markdown({ base: markdownLanguage })

/** 1-based numbers of the lines `buildHollowBullets` marks hollow. */
function hollowLines(doc: string): number[] {
  const state = EditorState.create({ doc, extensions: [md()] })
  const lines: number[] = []
  for (const iter = buildHollowBullets(state, [{ from: 0, to: doc.length }]).iter(); iter.value; iter.next()) {
    lines.push(state.doc.lineAt(iter.from).number)
  }
  return lines
}

describe('buildHollowBullets', () => {
  it('alternates with depth: top level solid, one level in hollow, two in solid, …', () => {
    expect(hollowLines(['- zero', '    - one', '        - two', '            - three', '                - four', '- zero again'].join('\n'))).toEqual([2, 4])
  })

  it('marks every item of a nested list, and treats `*` and `+` like `-`', () => {
    expect(hollowLines(['* zero', '    + one', '    + one again', '* zero'].join('\n'))).toEqual([2, 3])
  })

  it('counts depth by nesting, not by the width of the indent', () => {
    expect(hollowLines(['- zero', '  - one', '    - two'].join('\n'))).toEqual([2])
    expect(hollowLines(['- zero', '\t- one', '\t\t- two'].join('\n'))).toEqual([2])
  })

  it('counts a numbered parent as a level, and never marks a numbered item', () => {
    expect(hollowLines(['1. zero', '    - one', '        - two', '    1. numbered one'].join('\n'))).toEqual([2])
  })

  it('applies to task items and lists inside a quote too', () => {
    expect(hollowLines(['- [ ] zero', '    - [x] one'].join('\n'))).toEqual([2])
    expect(hollowLines(['> - zero', '>     - one'].join('\n'))).toEqual([2])
  })

  it('marks nothing outside the given ranges, and nothing in a doc without nested bullets', () => {
    const doc = ['- zero', '    - one', 'text', '- zero', '    - one'].join('\n')
    const state = EditorState.create({ doc, extensions: [md()] })
    const set = buildHollowBullets(state, [{ from: state.doc.line(3).from, to: doc.length }])
    expect(set.size).toBe(1)
    expect(state.doc.lineAt(set.iter().from).number).toBe(5)
    expect(hollowLines('- a\n- b\n\ntext\n\n1. c\n---\n-5 degrees')).toEqual([])
  })
})

describe('alternatingBullets (mounted)', () => {
  const views: EditorView[] = []
  afterEach(() => {
    while (views.length) views.pop()!.destroy()
    document.body.innerHTML = ''
  })

  function mount(doc: string): EditorView {
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    const view = new EditorView({ parent, state: EditorState.create({ doc, extensions: [md(), alternatingBullets()] }) })
    views.push(view)
    return view
  }

  const hollow = (view: EditorView) => Array.from(view.contentDOM.querySelectorAll('.cm-line')).map((line) => line.classList.contains('cm-list-hollow'))

  it('puts the class on the lines of odd-depth bullets', () => {
    expect(hollow(mount('- zero\n    - one\n        - two'))).toEqual([false, true, false])
  })

  it('follows the bullet as it is nested and un-nested', () => {
    const view = mount('- zero\n- one')
    expect(hollow(view)).toEqual([false, false])
    view.dispatch({ changes: { from: 7, insert: '    ' } })
    expect(hollow(view)).toEqual([false, true])
    view.dispatch({ changes: { from: 7, to: 11 } })
    expect(hollow(view)).toEqual([false, false])
  })
})
