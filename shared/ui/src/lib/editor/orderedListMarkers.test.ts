// Nested numbered items display 1. → a. → i. by depth while the markdown keeps
// digits. Pure helpers plus a mounted strata-mode view (jsdom).
import { afterEach, describe, expect, it } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { createModeExtension } from 'strata-editor'
import { displayMarker, numberStyleForDepth, orderedListMarkers, toAlpha, toRoman } from './orderedListMarkers'

describe('ordered list marker labels', () => {
  it('cycles decimal → alpha → roman with depth', () => {
    expect([1, 2, 3, 4, 5, 6].map(numberStyleForDepth)).toEqual(['decimal', 'alpha', 'roman', 'decimal', 'alpha', 'roman'])
  })

  it('spells letters and numerals', () => {
    expect([1, 2, 26, 27, 28, 52, 53].map(toAlpha)).toEqual(['a', 'b', 'z', 'aa', 'ab', 'az', 'ba'])
    expect([1, 2, 3, 4, 9, 14, 40, 1999].map(toRoman)).toEqual(['i', 'ii', 'iii', 'iv', 'ix', 'xiv', 'xl', 'mcmxcix'])
  })

  it('maps a source marker by depth and keeps the delimiter', () => {
    expect(displayMarker('2.', 1)).toBeNull()
    expect(displayMarker('2.', 2)).toBe('b.')
    expect(displayMarker('3)', 3)).toBe('iii)')
    expect(displayMarker('-', 2)).toBeNull()
  })
})

describe('orderedListMarkers (mounted)', () => {
  const views: EditorView[] = []
  afterEach(() => {
    while (views.length) views.pop()!.destroy()
    document.body.innerHTML = ''
  })

  function mount(doc: string, mode: 'live' | 'read' | 'source' = 'live', cursor = doc.length): EditorView {
    const parent = document.createElement('div')
    document.body.appendChild(parent)
    const view = new EditorView({
      parent,
      state: EditorState.create({
        doc,
        selection: EditorSelection.cursor(cursor),
        extensions: [markdown({ base: markdownLanguage }), createModeExtension(mode), orderedListMarkers()],
      }),
    })
    views.push(view)
    return view
  }
  const labels = (view: EditorView) => Array.from(view.contentDOM.querySelectorAll('.cm-list-number')).map((el) => el.textContent)

  const doc = ['1. top', '    1. one', '    2. two', '        1. deep', '        2. deeper', '2. top again', 'end'].join('\n')

  it('shows a./b. one level in and i./ii. two levels in, leaving top-level digits to strata', () => {
    expect(labels(mount(doc))).toEqual(['a.', 'b.', 'i.', 'ii.'])
  })

  it('keeps the source digits (the markdown is unchanged)', () => {
    expect(mount(doc).state.doc.toString()).toBe(doc)
  })

  it('shows the editable source on the cursor line, like strata', () => {
    const view = mount(doc, 'live', doc.indexOf('two'))
    expect(labels(view)).toEqual(['a.', 'i.', 'ii.'])
    expect(view.contentDOM.textContent).toContain('2. two')
  })

  it('labels every line in read mode and none in source mode', () => {
    expect(labels(mount(doc, 'read', doc.indexOf('two')))).toEqual(['a.', 'b.', 'i.', 'ii.'])
    expect(labels(mount(doc, 'source'))).toEqual([])
  })

  it('counts a bullet parent as a level', () => {
    expect(labels(mount('- top\n    1. one\nend'))).toEqual(['a.'])
  })
})
