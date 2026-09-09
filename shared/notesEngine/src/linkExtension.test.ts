// WAB-193 — markdown hyperlinks in the notes editor. `[text](url)` must render
// as just the link text (syntax hidden while the cursor is elsewhere), the raw
// markdown must come back when the cursor is on that line, and clicking the
// rendered link must open the URL (through an injectable opener — the desktop
// wires `window.open`, which Electron's main process hands to the system browser).
import { afterEach, describe, expect, it, vi } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { markdownLinkExtension, normalizeLinkHref } from './linkExtension'

const views: EditorView[] = []
afterEach(() => {
  while (views.length) views.pop()!.destroy()
  document.body.innerHTML = ''
})

function mount(doc: string, cursor: number, open = vi.fn()): { view: EditorView; open: ReturnType<typeof vi.fn> } {
  const parent = document.createElement('div')
  document.body.appendChild(parent)
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc,
      selection: EditorSelection.cursor(cursor),
      extensions: [markdown({ base: markdownLanguage }), markdownLinkExtension({ open })],
    }),
  })
  views.push(view)
  return { view, open }
}

function lineTexts(view: EditorView): string[] {
  return Array.from(view.contentDOM.querySelectorAll('.cm-line')).map((l) => l.textContent ?? '')
}

function linkEl(view: EditorView): HTMLElement {
  const el = view.contentDOM.querySelector<HTMLElement>('[data-href]')
  if (!el) throw new Error('no rendered link in ' + view.contentDOM.innerHTML)
  return el
}

function mouseDown(target: Element, init: MouseEventInit = {}): MouseEvent {
  const ev = new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0, ...init })
  target.dispatchEvent(ev)
  return ev
}

const DOC = 'see [here](https://app.phoebe-staging.dev/outreaches/3c8a1cc2) now\nsecond line'
const URL = 'https://app.phoebe-staging.dev/outreaches/3c8a1cc2'

describe('markdownLinkExtension — rendering', () => {
  it('hides the link syntax and shows only the text when the cursor is on another line', () => {
    const { view } = mount(DOC, DOC.length)
    expect(lineTexts(view)[0]).toBe('see here now')
    const link = linkEl(view)
    expect(link.textContent).toBe('here')
    expect(link.dataset.href).toBe(URL)
    expect(link.classList.contains('cm-link')).toBe(true)
  })

  it('reveals the raw markdown while the cursor is on the link line', () => {
    const { view } = mount(DOC, 2)
    expect(lineTexts(view)[0]).toBe('see [here](https://app.phoebe-staging.dev/outreaches/3c8a1cc2) now')
    // Still addressable so Cmd/Ctrl+click can open it from the raw source.
    expect(linkEl(view).dataset.href).toBe(URL)
  })

  it('accepts an angle-bracketed destination `[text](<url>)` (the form in the ticket)', () => {
    const doc = '[here](<https://app.phoebe-staging.dev/outreaches/3c8a1cc2>)\n'
    const { view } = mount(doc, doc.length)
    expect(lineTexts(view)[0]).toBe('here')
    expect(linkEl(view).dataset.href).toBe(URL)
  })

  it('drops a link title from the rendered text', () => {
    const doc = 'a [docs](https://example.com/docs "Docs") b\n'
    const { view } = mount(doc, doc.length)
    expect(lineTexts(view)[0]).toBe('a docs b')
    expect(linkEl(view).dataset.href).toBe('https://example.com/docs')
  })

  it('renders autolinks `<https://…>` and bare URLs as links', () => {
    const doc = 'go <https://a.example/c> and https://bare.example/z\n'
    const { view } = mount(doc, doc.length)
    expect(lineTexts(view)[0]).toBe('go https://a.example/c and https://bare.example/z')
    const hrefs = Array.from(view.contentDOM.querySelectorAll<HTMLElement>('[data-href]')).map((e) => e.dataset.href)
    expect(hrefs).toEqual(['https://a.example/c', 'https://bare.example/z'])
  })

  it('leaves links inside code untouched and never marks unsafe schemes', () => {
    const doc = '`[x](https://code.example)` and [evil](javascript:alert(1))\n'
    const { view } = mount(doc, doc.length)
    expect(view.contentDOM.querySelector('[data-href]')).toBeNull()
  })

  it('re-renders when the cursor leaves the link line', () => {
    const { view } = mount(DOC, 2)
    expect(lineTexts(view)[0]).toContain('](')
    view.dispatch({ selection: EditorSelection.cursor(DOC.length) })
    expect(lineTexts(view)[0]).toBe('see here now')
  })
})

describe('markdownLinkExtension — opening', () => {
  it('opens the URL on a plain click of the rendered link without moving the cursor', () => {
    const { view, open } = mount(DOC, DOC.length)
    const ev = mouseDown(linkEl(view))
    expect(open).toHaveBeenCalledTimes(1)
    expect(open).toHaveBeenCalledWith(URL)
    expect(ev.defaultPrevented).toBe(true)
    expect(view.state.selection.main.head).toBe(DOC.length)
    expect(view.state.doc.toString()).toBe(DOC)
  })

  it('opens the URL on Cmd/Ctrl+click of the raw source on the active line', () => {
    const { view, open } = mount(DOC, 2)
    mouseDown(linkEl(view), { metaKey: true })
    expect(open).toHaveBeenCalledWith(URL)
    open.mockClear()
    mouseDown(linkEl(view), { ctrlKey: true })
    expect(open).toHaveBeenCalledWith(URL)
  })

  it('does not open on a plain click of the raw source (that is editing)', () => {
    const { view, open } = mount(DOC, 2)
    mouseDown(linkEl(view))
    expect(open).not.toHaveBeenCalled()
  })

  it('ignores right / middle clicks', () => {
    const { view, open } = mount(DOC, DOC.length)
    mouseDown(linkEl(view), { button: 2 })
    mouseDown(linkEl(view), { button: 1 })
    expect(open).not.toHaveBeenCalled()
  })
})

describe('normalizeLinkHref', () => {
  it('strips angle brackets and whitespace, allows http(s) and mailto', () => {
    expect(normalizeLinkHref('<https://a.example/b>')).toBe('https://a.example/b')
    expect(normalizeLinkHref('  http://a.example ')).toBe('http://a.example')
    expect(normalizeLinkHref('mailto:someone@example.com')).toBe('mailto:someone@example.com')
  })
  it('upgrades GFM www. and e-mail autolinks to real URLs', () => {
    expect(normalizeLinkHref('www.example.com/path')).toBe('https://www.example.com/path')
    expect(normalizeLinkHref('someone@example.com')).toBe('mailto:someone@example.com')
  })
  it('rejects anything else', () => {
    expect(normalizeLinkHref('javascript:alert(1)')).toBeNull()
    expect(normalizeLinkHref('file:///etc/passwd')).toBeNull()
    expect(normalizeLinkHref('relative/path')).toBeNull()
    expect(normalizeLinkHref('')).toBeNull()
  })
})
