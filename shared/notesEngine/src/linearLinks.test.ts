// WAB-217 — Linear issue links in notes. Pasting a Linear issue URL into a note
// must be detected and turned into a tidy markdown link (`[WAB-217](url)`),
// upgraded to `[WAB-217: <title>](url)` once the connected Linear account has
// answered, and Linear links must render with the issue badge styling.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { markdownLinkExtension } from './linkExtension'
import {
  formatLinearIssueLink,
  linearLinkExtension,
  parseLinearIssueUrl,
  type LinearIssue,
  type LinearIssueRef,
  type LinearIssueResolver,
} from './linearLinks'

const URL = 'https://linear.app/wabarurse/issue/WAB-217/linear'
const REF: LinearIssueRef = { workspace: 'wabarurse', identifier: 'WAB-217', url: URL }

describe('parseLinearIssueUrl', () => {
  it('recognises issue URLs with and without a slug, query or fragment', () => {
    expect(parseLinearIssueUrl(URL)).toEqual(REF)
    expect(parseLinearIssueUrl('https://linear.app/wabarurse/issue/WAB-217')).toEqual({ ...REF, url: 'https://linear.app/wabarurse/issue/WAB-217' })
    expect(parseLinearIssueUrl(`${URL}#comment-abc`)).toEqual({ ...REF, url: `${URL}#comment-abc` })
    expect(parseLinearIssueUrl(`${URL}?noRedirect=1`)?.identifier).toBe('WAB-217')
    expect(parseLinearIssueUrl('http://linear.app/team-x/issue/tx-9/some-slug')?.identifier).toBe('TX-9')
    expect(parseLinearIssueUrl('http://linear.app/team-x/issue/tx-9/some-slug')?.workspace).toBe('team-x')
  })

  it('ignores everything that is not a Linear issue', () => {
    for (const s of [
      'https://linear.app/wabarurse',
      'https://linear.app/wabarurse/project/foo-1234',
      'https://linear.app/wabarurse/issue/',
      'https://example.com/wabarurse/issue/WAB-217',
      'https://notlinear.app/wabarurse/issue/WAB-217',
      'linear WAB-217',
      `see ${URL} now`,
      '',
    ]) {
      expect(parseLinearIssueUrl(s)).toBeNull()
    }
  })
})

describe('formatLinearIssueLink', () => {
  it('formats identifier-only and titled links, escaping brackets', () => {
    expect(formatLinearIssueLink(REF)).toBe(`[WAB-217](${URL})`)
    expect(formatLinearIssueLink(REF, 'linear')).toBe(`[WAB-217: linear](${URL})`)
    expect(formatLinearIssueLink(REF, 'fix [x] and\nmore   ')).toBe(`[WAB-217: fix \\[x\\] and more](${URL})`)
    expect(formatLinearIssueLink(REF, '   ')).toBe(`[WAB-217](${URL})`)
  })
})

const views: EditorView[] = []
afterEach(() => {
  while (views.length) views.pop()!.destroy()
  document.body.innerHTML = ''
})

function mount(doc: string, cursor: number, resolve?: LinearIssueResolver, extra: unknown[] = []): EditorView {
  const parent = document.createElement('div')
  document.body.appendChild(parent)
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc,
      selection: EditorSelection.cursor(cursor),
      extensions: [markdown({ base: markdownLanguage }), linearLinkExtension({ resolve }), ...(extra as never[])],
    }),
  })
  views.push(view)
  return view
}

function paste(view: EditorView, text: string): boolean {
  const ev = new Event('paste', { bubbles: true, cancelable: true })
  Object.defineProperty(ev, 'clipboardData', {
    value: { getData: (type: string) => (type === 'text/plain' ? text : ''), files: [] as File[], types: ['text/plain'] },
  })
  view.contentDOM.dispatchEvent(ev)
  return ev.defaultPrevented
}

const flush = () => new Promise((r) => setTimeout(r, 0))

describe('linearLinkExtension — paste', () => {
  it('turns a pasted issue URL into a markdown link and upgrades it with the title', async () => {
    const resolve = vi.fn(async (ref: LinearIssueRef) => ({ identifier: ref.identifier, title: 'linear', url: ref.url, state: 'Todo', workspace: ref.workspace }))
    const view = mount('ticket ', 7, resolve)

    expect(paste(view, URL)).toBe(true)
    expect(view.state.doc.toString()).toBe(`ticket [WAB-217](${URL})`)
    expect(view.state.selection.main.head).toBe(view.state.doc.length)
    expect(resolve).toHaveBeenCalledWith(REF)

    await flush()
    expect(view.state.doc.toString()).toBe(`ticket [WAB-217: linear](${URL})`)
    expect(view.state.selection.main.head).toBe(view.state.doc.length) // cursor stays after the link
  })

  it('keeps the identifier-only link when no account can resolve the issue', async () => {
    const resolve = vi.fn(async () => {
      throw new Error('404')
    })
    const view = mount('', 0, resolve)
    expect(paste(view, ` ${URL}\n`)).toBe(true)
    await flush()
    expect(view.state.doc.toString()).toBe(`[WAB-217](${URL})`)

    const plain = mount('', 0, undefined)
    expect(paste(plain, URL)).toBe(true)
    expect(plain.state.doc.toString()).toBe(`[WAB-217](${URL})`)
  })

  it('survives edits made while the title is being resolved', async () => {
    let answer: (title: string) => void = () => {}
    const resolve = vi.fn(() => new Promise<LinearIssue>((r) => {
      answer = (title) => r({ identifier: 'WAB-217', title, url: URL, state: 'Todo', workspace: 'wabarurse' })
    }))
    const view = mount('replace  please', 8, resolve)
    paste(view, URL)
    expect(view.state.doc.toString()).toBe(`replace [WAB-217](${URL}) please`)

    // The user keeps typing before Linear answers.
    view.dispatch({ changes: { from: 0, insert: 'note: ' } })
    answer('Support Linear')
    await flush()
    expect(view.state.doc.toString()).toBe(`note: replace [WAB-217: Support Linear](${URL}) please`)

    // ...and if the link is gone by then, nothing is touched.
    const gone = mount('', 0, resolve)
    paste(gone, URL)
    gone.dispatch({ changes: { from: 0, to: gone.state.doc.length, insert: 'cleared' } })
    answer('Late title')
    await flush()
    expect(gone.state.doc.toString()).toBe('cleared')
  })

  it('pasting over selected text keeps that text as the link label (lang-markdown pasteURLAsLink)', () => {
    const resolve = vi.fn()
    const view = mount('replace me please', 0, resolve)
    view.dispatch({ selection: EditorSelection.range(8, 10) })
    paste(view, URL)
    expect(view.state.doc.toString()).toBe(`replace [me](${URL}) please`)
    expect(resolve).not.toHaveBeenCalled()
  })

  it('leaves other pastes, code, and link destinations alone', () => {
    const resolve = vi.fn()
    for (const [doc, cursor, text] of [
      ['', 0, 'plain text'],
      ['', 0, `two links ${URL} and ${URL}`],
      ['`code `', 6, URL],
      ['```\n\n```', 4, URL],
      ['[title](', 8, URL],
      ['[title]()', 8, URL],
    ] as const) {
      const view = mount(doc, cursor, resolve)
      paste(view, text)
      // CodeMirror's default paste inserted the raw text; nothing was rewritten.
      expect(view.state.doc.toString(), `${JSON.stringify(doc)} + ${text}`).toBe(doc.slice(0, cursor) + text + doc.slice(cursor))
    }
    expect(resolve).not.toHaveBeenCalled()
  })
})

describe('Linear links render as issue badges', () => {
  function lineTexts(view: EditorView): string[] {
    return Array.from(view.contentDOM.querySelectorAll('.cm-line')).map((l) => l.textContent ?? '')
  }

  it('marks a [text](linear-url) link with the Linear class and issue id', () => {
    const doc = `see [WAB-217: linear](${URL}) now\nnext`
    const view = mount(doc, doc.length, undefined, [markdownLinkExtension({ open: vi.fn() })])
    expect(lineTexts(view)[0]).toBe('see WAB-217: linear now')
    const link = view.contentDOM.querySelector<HTMLElement>('[data-href]')!
    expect(link.classList.contains('cm-linear-link')).toBe(true)
    expect(link.dataset.linearIssue).toBe('WAB-217')
    expect(link.dataset.href).toBe(URL)

    const other = `see [here](https://example.com/x) now\nnext`
    const plain = mount(other, other.length, undefined, [markdownLinkExtension({ open: vi.fn() })])
    const el = plain.contentDOM.querySelector<HTMLElement>('[data-href]')!
    expect(el.classList.contains('cm-linear-link')).toBe(false)
    expect(el.dataset.linearIssue).toBeUndefined()
  })

  it('renders a bare Linear URL as its issue identifier and opens the URL on click', () => {
    const open = vi.fn()
    const doc = `todo ${URL} soon\nnext`
    const view = mount(doc, doc.length, undefined, [markdownLinkExtension({ open })])
    expect(lineTexts(view)[0]).toBe('todo WAB-217 soon')
    const link = view.contentDOM.querySelector<HTMLElement>('[data-href]')!
    expect(link.classList.contains('cm-linear-link')).toBe(true)
    expect(link.dataset.href).toBe(URL)
    link.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
    expect(open).toHaveBeenCalledWith(URL)
    expect(view.state.doc.toString()).toBe(doc)

    // On the cursor's line the raw URL is back for editing.
    view.dispatch({ selection: EditorSelection.cursor(2) })
    expect(lineTexts(view)[0]).toBe(`todo ${URL} soon`)
  })
})
