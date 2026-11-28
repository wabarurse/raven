// WAB-229 — wrapped rows of a list item start under the item's text, not under
// its marker. jsdom has no layout, so the measured path is driven with a
// stubbed `coordsAtPos`; the real alignment is asserted end to end in
// the deleted desktop e2e suite's list-hanging-indent.spec.ts.
import { afterEach, describe, expect, it } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import {
  buildHangingIndents,
  hangingIndentMeasured,
  listHangingIndent,
  listPrefixLength,
  renderKey,
  type HangingIndent,
} from './listHangingIndent'

describe('listPrefixLength', () => {
  it.each([
    ['- item', 2],
    ['* item', 2],
    ['+ item', 2],
    ['  - nested', 4],
    ['\t- tabbed', 3],
    ['1. ordered', 3],
    ['12) ordered', 4],
    ['- [ ] task', 6],
    ['- [x] done', 6],
    ['  - [ ] nested task', 8],
    ['-   wide gap', 4],
  ])('%j → %i', (text, len) => {
    expect(listPrefixLength(text)).toBe(len)
  })

  it.each(['plain text', '  indented text', '---', '-5 degrees', '-', '- ', '  - ', '- [ ] ', '1.', '#- not a list', ''])(
    'is 0 for %j',
    (text) => {
      expect(listPrefixLength(text)).toBe(0)
    },
  )
})

describe('buildHangingIndents', () => {
  const widths = new Map<string, HangingIndent>([
    [renderKey('- ', false), { hang: 19.2, pad: 0 }],
    [renderKey('- ', true), { hang: 12.5, pad: 8 }],
    [renderKey('  - ', false), { hang: 27.75, pad: 0 }],
  ])

  function decorate(doc: string, cursor = doc.length) {
    const state = EditorState.create({ doc, selection: EditorSelection.cursor(cursor), extensions: [markdown({ base: markdownLanguage })] })
    const applied = new Map<number, HangingIndent>()
    const set = buildHangingIndents(state, [{ from: 0, to: doc.length }], widths, applied)
    const styles: Record<number, string> = {}
    const cursorIter = set.iter()
    for (; cursorIter.value; cursorIter.next()) {
      styles[state.doc.lineAt(cursorIter.from).number] = cursorIter.value.spec.attributes.style
    }
    return { styles, applied }
  }

  it('pads a wrapped bullet by its measured prefix width and pulls the first row back by the same amount', () => {
    const doc = '- first item\nplain paragraph'
    const { styles } = decorate(doc, doc.length) // cursor on the paragraph → line 1 shows the bullet widget
    expect(styles).toEqual({ 1: 'padding-left:19.2px;text-indent:-19.2px' })
  })

  it('adds the prefix width on top of the line’s own padding', () => {
    // Cursor on line 1 → "cursor" rendering (raw `- `), whose sample carries an 8px base padding.
    const doc = '- first\n  - nested\nplain'
    const { styles, applied } = decorate(doc, 0)
    expect(styles).toEqual({
      1: 'padding-left:20.5px;text-indent:-12.5px',
      2: 'padding-left:27.75px;text-indent:-27.75px',
    })
    expect([...applied.keys()]).toEqual([0, doc.indexOf('  - nested')])
  })

  it('uses the widget width for lines the cursor is not on', () => {
    const { styles } = decorate('- first\n- second', '- first\n- second'.length)
    expect(styles[1]).toBe('padding-left:19.2px;text-indent:-19.2px')
    expect(styles[2]).toBe('padding-left:20.5px;text-indent:-12.5px')
  })

  it('leaves lines whose prefix has not been measured yet, and non-list lines, undecorated', () => {
    const { styles } = decorate('1. ordered\n- [ ] task\nplain\n    - deep', 0)
    expect(styles).toEqual({})
  })
})

describe('listHangingIndent (view plugin)', () => {
  const views: EditorView[] = []
  afterEach(() => {
    while (views.length) views.pop()!.destroy()
    document.body.innerHTML = ''
  })

  // jsdom lays nothing out; pretend every character is 7px wide so the
  // plugin's measurement sees a prefix width and re-renders with it.
  // CodeMirror's base theme gives every `.cm-line` 6px of left padding, which
  // the plugin must keep underneath the hanging indent.
  function mount(doc: string, charWidth = 7): { view: EditorView; rerenders: () => number } {
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    let rerenders = 0
    const view = new EditorView({
      parent,
      state: EditorState.create({
        doc,
        selection: EditorSelection.cursor(doc.length),
        extensions: [
          markdown({ base: markdownLanguage }),
          listHangingIndent(),
          EditorView.updateListener.of((update) => {
            for (const tr of update.transactions) if (tr.effects.some((e) => e.is(hangingIndentMeasured))) rerenders++
          }),
        ],
      }),
    })
    view.coordsAtPos = (pos: number) => {
      const line = view.state.doc.lineAt(pos)
      const x = (pos - line.from) * charWidth
      return { left: x, right: x, top: 0, bottom: 20 }
    }
    views.push(view)
    return { view, rerenders: () => rerenders }
  }

  // Run the pending DOM measurement and let the deferred re-render dispatch.
  const flush = async (view: EditorView) => {
    ;(view as unknown as { measure(): void }).measure()
    await Promise.resolve()
    await Promise.resolve()
  }

  const hangingLines = () =>
    Array.from(document.querySelectorAll<HTMLElement>('.cm-line')).map((line) => ({
      text: line.textContent,
      hanging: line.classList.contains('cm-list-hanging'),
      paddingLeft: line.style.paddingLeft,
      textIndent: line.style.textIndent,
    }))

  it('decorates list lines after the first measurement and leaves plain lines alone', async () => {
    const { view, rerenders } = mount('- first item\n  - nested item\nplain paragraph')
    expect(hangingLines().every((l) => !l.hanging)).toBe(true)
    expect(rerenders()).toBe(0)

    await flush(view)
    expect(rerenders()).toBe(1)
    expect(hangingLines()).toEqual([
      { text: '- first item', hanging: true, paddingLeft: '20px', textIndent: '-14px' },
      { text: '  - nested item', hanging: true, paddingLeft: '34px', textIndent: '-28px' },
      { text: 'plain paragraph', hanging: false, paddingLeft: '', textIndent: '' },
    ])
  })

  it('does not re-render again while the measured widths are unchanged', async () => {
    const { view, rerenders } = mount('- item one\n- item two')
    await flush(view)
    expect(rerenders()).toBe(1)
    await flush(view)
    await flush(view)
    expect(rerenders()).toBe(1)
  })

  it('applies a cached width to a newly typed list line before it is measured', async () => {
    const { view } = mount('- first item')
    await flush(view)
    view.dispatch({
      changes: { from: view.state.doc.length, insert: '\n- second item' },
      selection: EditorSelection.cursor(view.state.doc.length + '\n- second item'.length),
    })
    // Line 1 is no longer the cursor line, so it needs the not-yet-measured
    // "widget" width; line 2 is the cursor line and reuses the cached one.
    expect(hangingLines()).toEqual([
      { text: '- first item', hanging: false, paddingLeft: '', textIndent: '' },
      { text: '- second item', hanging: true, paddingLeft: '20px', textIndent: '-14px' },
    ])
    await flush(view)
    expect(hangingLines()[0]).toEqual({ text: '- first item', hanging: true, paddingLeft: '20px', textIndent: '-14px' })
  })
})
