// WAB-231 — one registry of app links (Claude, ChatGPT, Gemini, Notion, Slack,
// Linear, GitHub, Google Drive, Gmail, Outlook). A pasted URL of any of them
// becomes `[<label>](url)`; a bare URL in existing content renders as a badge
// with `data-app=<id>`; an explicit `[text](url)` keeps its text but gets the
// badge. Carries the WAB-217 Linear cases (identifier link, title upgrade).
import { afterEach, describe, expect, it, vi } from 'vitest'
import { EditorSelection, EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { markdownLinkExtension } from './linkExtension'
import { APP_LINKS, appLinkExtension, formatAppLink, matchAppLink, type AppLinkId } from './appLinks'
import {
  formatLinearIssueLink,
  linearLinkExtension,
  parseLinearIssueUrl,
  type LinearIssue,
  type LinearIssueRef,
  type LinearIssueResolver,
} from './linearLinks'

const LINEAR_URL = 'https://linear.app/wabarurse/issue/WAB-217/linear'
const REF: LinearIssueRef = { workspace: 'wabarurse', identifier: 'WAB-217', url: LINEAR_URL }

// One row per URL shape the ticket lists: [url, app id, label].
const MATCHES: Array<[string, AppLinkId, string]> = [
  ['https://claude.ai/chat/1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d', 'claude', 'Claude'],
  ['https://claude.ai/code/session_01ABC', 'claude', 'Claude'],
  ['https://claude.ai/share/1a2b3c4d', 'claude', 'Claude'],
  ['https://chatgpt.com/c/67a1b2c3-d4e5-8f01-9a2b-3c4d5e6f7a8b', 'chatgpt', 'ChatGPT'],
  ['https://chatgpt.com/share/67a1b2c3', 'chatgpt', 'ChatGPT'],
  ['https://chat.openai.com/c/67a1b2c3-d4e5-8f01-9a2b-3c4d5e6f7a8b', 'chatgpt', 'ChatGPT'],
  ['https://chat.openai.com/share/abc', 'chatgpt', 'ChatGPT'],
  ['https://gemini.google.com/app/8f1c2d3e4a5b6c7d', 'gemini', 'Gemini'],
  ['https://gemini.google.com/share/8f1c2d3e', 'gemini', 'Gemini'],
  ['https://www.notion.so/acme/Roadmap-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d', 'notion', 'Notion'],
  ['https://notion.so/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d', 'notion', 'Notion'],
  ['https://acme.notion.site/Public-page-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d', 'notion', 'Notion'],
  ['https://acme.slack.com/archives/C024BE91L/p1700000000000123', 'slack', '#C024BE91L'],
  ['https://acme.slack.com/archives/C024BE91L', 'slack', '#C024BE91L'],
  ['https://acme.slack.com/archives/C024BE91L/p1700000000000123?thread_ts=1700000000.000123&cid=C024BE91L', 'slack', '#C024BE91L'],
  ['https://acme.slack.com/docs/T024BE7LD/F0123ABC', 'slack', 'Slack'],
  ['https://acme.slack.com/canvas/C024BE91L', 'slack', 'Slack'],
  ['https://app.slack.com/client/T024BE7LD/C024BE91L', 'slack', '#C024BE91L'],
  [LINEAR_URL, 'linear', 'WAB-217'],
  ['https://linear.app/wabarurse/issue/WAB-217', 'linear', 'WAB-217'],
  ['https://github.com/wabarurse/twozero2', 'github', 'wabarurse/twozero2'],
  ['https://github.com/wabarurse/twozero2/', 'github', 'wabarurse/twozero2'],
  ['https://github.com/wabarurse/twozero2/pull/41', 'github', 'wabarurse/twozero2#41'],
  ['https://github.com/wabarurse/twozero2/pull/41/files', 'github', 'wabarurse/twozero2#41'],
  ['https://github.com/wabarurse/twozero2/issues/7#issuecomment-1', 'github', 'wabarurse/twozero2#7'],
  ['https://github.com/wabarurse/twozero2/discussions/12', 'github', 'wabarurse/twozero2#12'],
  ['https://github.com/wabarurse/twozero2/commit/6869b45f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a', 'github', 'wabarurse/twozero2@6869b45'],
  ['https://github.com/wabarurse/twozero2/blob/main/CLAUDE.md', 'github', 'wabarurse/twozero2'],
  ['https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit', 'google-drive', 'Google Doc'],
  ['https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit?usp=sharing#heading=h.abc', 'google-drive', 'Google Doc'],
  ['https://docs.google.com/spreadsheets/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit#gid=0', 'google-drive', 'Google Sheet'],
  ['https://docs.google.com/presentation/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit#slide=id.p', 'google-drive', 'Google Slides'],
  ['https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/view?usp=sharing', 'google-drive', 'Google Drive'],
  ['https://drive.google.com/drive/folders/1AbCdEfGhIjKlMnOpQrStUvWxYz', 'google-drive', 'Google Drive'],
  ['https://drive.google.com/drive/u/0/folders/1AbCdEfGhIjKlMnOpQrStUvWxYz', 'google-drive', 'Google Drive'],
  ['https://drive.google.com/open?id=1AbCdEfGhIjKlMnOpQrStUvWxYz', 'google-drive', 'Google Drive'],
  ['https://mail.google.com/mail/u/0/#inbox/FMfcgzGxRdvQwLmPqSzTkVbNhJk', 'gmail', 'Gmail'],
  ['https://mail.google.com/mail/u/1/#all/FMfcgzGxRdvQwLmPqSzTkVbNhJk', 'gmail', 'Gmail'],
  ['https://mail.google.com/mail/#inbox/FMfcgzGxRdvQwLmPqSzTkVbNhJk', 'gmail', 'Gmail'],
  ['https://outlook.live.com/mail/0/inbox/id/AQMkADAwATY3ZmYAZS0', 'outlook', 'Outlook'],
  ['https://outlook.office.com/mail/inbox/id/AAQkADAwATY3ZmYAZS0', 'outlook', 'Outlook'],
  ['https://outlook.office365.com/mail/deeplink/read/AAQkADAwATY3', 'outlook', 'Outlook'],
]

const NEGATIVES = [
  'https://example.com/x',
  'https://github.com',
  'https://github.com/wabarurse',
  'https://gist.github.com/wabarurse/abc',
  'https://claude.ai',
  'https://claude.ai/',
  'https://chatgpt.com/',
  'https://gemini.google.com',
  'https://www.google.com/search?q=notion.so',
  'https://slack.com/intl/en-gb/pricing',
  'https://api.slack.com/methods',
  'https://linear.app/wabarurse',
  'https://linear.app/wabarurse/project/foo-1234',
  'https://docs.google.com/',
  'https://docs.google.com/forms/d/abc/viewform',
  'https://mail.google.com/',
  'https://outlook.live.com/',
  'https://outlook.office.com/calendar/view/month',
  'https://notgithub.com/wabarurse/twozero2/pull/41',
  'https://github.com.evil.io/wabarurse/twozero2',
  'https://evil.io/github.com/wabarurse/twozero2',
  'ftp://github.com/wabarurse/twozero2',
  'github.com/wabarurse/twozero2',
  'https://claude.ai/chat/abc https://claude.ai/chat/def',
  `see ${LINEAR_URL} now`,
  'plain text',
  '',
]

describe('app link registry', () => {
  it('has one entry per app, in the order the badges are documented', () => {
    expect(APP_LINKS.map((app) => app.id)).toEqual(['claude', 'chatgpt', 'gemini', 'notion', 'slack', 'linear', 'github', 'google-drive', 'gmail', 'outlook'])
    for (const app of APP_LINKS) expect(app.name, app.id).toBeTruthy()
  })

  it.each(MATCHES)('%s → %s "%s"', (url, app, label) => {
    const match = matchAppLink(url)
    expect(match).not.toBeNull()
    expect(match!.app).toBe(app)
    expect(match!.label).toBe(label)
    expect(match!.url).toBe(url)
  })

  it('trims surrounding whitespace but keeps the URL itself', () => {
    expect(matchAppLink(` ${LINEAR_URL}\n`)).toMatchObject({ app: 'linear', label: 'WAB-217', url: LINEAR_URL })
    expect(matchAppLink('  https://github.com/a/b  ')?.url).toBe('https://github.com/a/b')
  })

  it.each(NEGATIVES)('ignores %j', (url) => {
    expect(matchAppLink(url)).toBeNull()
  })

  it('formats a markdown link from a match, escaping brackets in a custom text', () => {
    const gh = matchAppLink('https://github.com/wabarurse/twozero2/pull/41')!
    expect(formatAppLink(gh)).toBe('[wabarurse/twozero2#41](https://github.com/wabarurse/twozero2/pull/41)')
    expect(formatAppLink(gh, 'fix [x]')).toBe('[fix \\[x\\]](https://github.com/wabarurse/twozero2/pull/41)')
  })
})

describe('Linear helpers stay exported (WAB-217 callers)', () => {
  it('parseLinearIssueUrl recognises issue URLs with and without a slug, query or fragment', () => {
    expect(parseLinearIssueUrl(LINEAR_URL)).toEqual(REF)
    expect(parseLinearIssueUrl('https://linear.app/wabarurse/issue/WAB-217')).toEqual({ ...REF, url: 'https://linear.app/wabarurse/issue/WAB-217' })
    expect(parseLinearIssueUrl(`${LINEAR_URL}#comment-abc`)).toEqual({ ...REF, url: `${LINEAR_URL}#comment-abc` })
    expect(parseLinearIssueUrl(`${LINEAR_URL}?noRedirect=1`)?.identifier).toBe('WAB-217')
    expect(parseLinearIssueUrl('http://linear.app/team-x/issue/tx-9/some-slug')).toMatchObject({ identifier: 'TX-9', workspace: 'team-x' })
    for (const s of ['https://linear.app/wabarurse', 'https://example.com/wabarurse/issue/WAB-217', 'https://notlinear.app/wabarurse/issue/WAB-217', 'linear WAB-217', '']) {
      expect(parseLinearIssueUrl(s)).toBeNull()
    }
  })

  it('formatLinearIssueLink formats identifier-only and titled links, escaping brackets', () => {
    expect(formatLinearIssueLink(REF)).toBe(`[WAB-217](${LINEAR_URL})`)
    expect(formatLinearIssueLink(REF, 'linear')).toBe(`[WAB-217: linear](${LINEAR_URL})`)
    expect(formatLinearIssueLink(REF, 'fix [x] and\nmore   ')).toBe(`[WAB-217: fix \\[x\\] and more](${LINEAR_URL})`)
    expect(formatLinearIssueLink(REF, '   ')).toBe(`[WAB-217](${LINEAR_URL})`)
  })

  it('linearLinkExtension is the registry paste handler', () => {
    expect(linearLinkExtension).toBe(appLinkExtension)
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
      extensions: [markdown({ base: markdownLanguage }), appLinkExtension({ resolve }), ...(extra as never[])],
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

describe('appLinkExtension — paste', () => {
  it.each(MATCHES)('pasting %s writes [%s-label](url)', (url, _app, label) => {
    const view = mount('see ', 4)
    expect(paste(view, url)).toBe(true)
    expect(view.state.doc.toString()).toBe(`see [${label}](${url})`)
    expect(view.state.selection.main.head).toBe(view.state.doc.length)
  })

  it('turns a pasted Linear issue URL into a markdown link and upgrades it with the title', async () => {
    const resolve = vi.fn(async (ref: LinearIssueRef) => ({ identifier: ref.identifier, title: 'linear', url: ref.url, state: 'Todo', workspace: ref.workspace }))
    const view = mount('ticket ', 7, resolve)

    expect(paste(view, LINEAR_URL)).toBe(true)
    expect(view.state.doc.toString()).toBe(`ticket [WAB-217](${LINEAR_URL})`)
    expect(view.state.selection.main.head).toBe(view.state.doc.length)
    expect(resolve).toHaveBeenCalledWith(REF)

    await flush()
    expect(view.state.doc.toString()).toBe(`ticket [WAB-217: linear](${LINEAR_URL})`)
    expect(view.state.selection.main.head).toBe(view.state.doc.length)
  })

  it('only Linear links are resolved; other apps never hit the resolver', async () => {
    const resolve = vi.fn(async () => ({ identifier: 'X', title: 'nope', url: '', state: '', workspace: '' }))
    const view = mount('', 0, resolve)
    paste(view, 'https://github.com/wabarurse/twozero2/pull/41')
    await flush()
    expect(resolve).not.toHaveBeenCalled()
    expect(view.state.doc.toString()).toBe('[wabarurse/twozero2#41](https://github.com/wabarurse/twozero2/pull/41)')
  })

  it('keeps the identifier-only link when no account can resolve the issue', async () => {
    const resolve = vi.fn(async () => {
      throw new Error('404')
    })
    const view = mount('', 0, resolve)
    expect(paste(view, ` ${LINEAR_URL}\n`)).toBe(true)
    await flush()
    expect(view.state.doc.toString()).toBe(`[WAB-217](${LINEAR_URL})`)

    const plain = mount('', 0, undefined)
    expect(paste(plain, LINEAR_URL)).toBe(true)
    expect(plain.state.doc.toString()).toBe(`[WAB-217](${LINEAR_URL})`)
  })

  it('survives edits made while the title is being resolved', async () => {
    let answer: (title: string) => void = () => {}
    const resolve = vi.fn(() => new Promise<LinearIssue>((r) => {
      answer = (title) => r({ identifier: 'WAB-217', title, url: LINEAR_URL, state: 'Todo', workspace: 'wabarurse' })
    }))
    const view = mount('replace  please', 8, resolve)
    paste(view, LINEAR_URL)
    expect(view.state.doc.toString()).toBe(`replace [WAB-217](${LINEAR_URL}) please`)

    view.dispatch({ changes: { from: 0, insert: 'note: ' } })
    answer('Support Linear')
    await flush()
    expect(view.state.doc.toString()).toBe(`note: replace [WAB-217: Support Linear](${LINEAR_URL}) please`)

    const gone = mount('', 0, resolve)
    paste(gone, LINEAR_URL)
    gone.dispatch({ changes: { from: 0, to: gone.state.doc.length, insert: 'cleared' } })
    answer('Late title')
    await flush()
    expect(gone.state.doc.toString()).toBe('cleared')
  })

  it('pasting over selected text keeps that text as the link label (lang-markdown pasteURLAsLink)', () => {
    const resolve = vi.fn()
    const view = mount('replace me please', 0, resolve)
    view.dispatch({ selection: EditorSelection.range(8, 10) })
    paste(view, 'https://github.com/wabarurse/twozero2')
    expect(view.state.doc.toString()).toBe('replace [me](https://github.com/wabarurse/twozero2) please')
    expect(resolve).not.toHaveBeenCalled()
  })

  it('leaves other pastes, code, and link destinations alone', () => {
    const resolve = vi.fn()
    const GH = 'https://github.com/wabarurse/twozero2/pull/41'
    for (const [doc, cursor, text] of [
      ['', 0, 'plain text'],
      ['', 0, 'https://example.com/x'],
      ['', 0, `two links ${GH} and ${LINEAR_URL}`],
      ['`code `', 6, GH],
      ['```\n\n```', 4, 'https://www.notion.so/acme/Page-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d'],
      ['[title](', 8, LINEAR_URL],
      ['[title]()', 8, 'https://docs.google.com/document/d/1AbC/edit'],
      ['![alt](', 7, 'https://drive.google.com/file/d/1AbC/view'],
    ] as const) {
      const view = mount(doc, cursor, resolve)
      paste(view, text)
      expect(view.state.doc.toString(), `${JSON.stringify(doc)} + ${text}`).toBe(doc.slice(0, cursor) + text + doc.slice(cursor))
    }
    expect(resolve).not.toHaveBeenCalled()
  })
})

describe('app links render as badges', () => {
  function lineTexts(view: EditorView): string[] {
    return Array.from(view.contentDOM.querySelectorAll('.cm-line')).map((l) => l.textContent ?? '')
  }
  const render = (doc: string, open = vi.fn()) => mount(doc, doc.length, undefined, [markdownLinkExtension({ open })])

  it.each(MATCHES)('a bare %s renders as the "%s" badge labelled "%s"', (url, app, label) => {
    const doc = `todo ${url} soon\nnext`
    const view = render(doc)
    expect(lineTexts(view)[0]).toBe(`todo ${label} soon`)
    const badge = view.contentDOM.querySelector<HTMLElement>('[data-href]')!
    expect(badge.classList.contains('cm-app-link')).toBe(true)
    expect(badge.dataset.app).toBe(app)
    expect(badge.dataset.href).toBe(url)
    expect(badge.title).toBe(url)
  })

  it('an explicit [text](url) keeps its text and gets the app badge', () => {
    const doc = 'see [the PR](https://github.com/wabarurse/twozero2/pull/41) and [Roadmap](https://www.notion.so/acme/Roadmap-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d) now\nnext'
    const view = render(doc)
    expect(lineTexts(view)[0]).toBe('see the PR and Roadmap now')
    const badges = Array.from(view.contentDOM.querySelectorAll<HTMLElement>('[data-href]'))
    expect(badges.map((b) => [b.dataset.app, b.textContent, b.classList.contains('cm-app-link')])).toEqual([
      ['github', 'the PR', true],
      ['notion', 'Roadmap', true],
    ])
  })

  it('a plain link and a random bare URL get no badge', () => {
    const doc = 'see [here](https://example.com/x) or https://example.com/y now\nnext'
    const view = render(doc)
    expect(lineTexts(view)[0]).toBe('see here or https://example.com/y now')
    const links = Array.from(view.contentDOM.querySelectorAll<HTMLElement>('[data-href]'))
    expect(links).toHaveLength(2)
    for (const el of links) {
      expect(el.classList.contains('cm-app-link')).toBe(false)
      expect(el.dataset.app).toBeUndefined()
    }
  })

  it('Linear badges keep the WAB-217 class and issue attribute', () => {
    const doc = `see [WAB-217: linear](${LINEAR_URL}) and ${LINEAR_URL}\nnext`
    const view = render(doc)
    expect(lineTexts(view)[0]).toBe('see WAB-217: linear and WAB-217')
    const badges = Array.from(view.contentDOM.querySelectorAll<HTMLElement>('[data-href]'))
    expect(badges).toHaveLength(2)
    for (const b of badges) {
      expect(b.classList.contains('cm-linear-link')).toBe(true)
      expect(b.dataset.app).toBe('linear')
      expect(b.dataset.linearIssue).toBe('WAB-217')
    }
  })

  it('opens the URL on click and shows the raw URL back on the cursor line', () => {
    const open = vi.fn()
    const url = 'https://mail.google.com/mail/u/0/#inbox/FMfcgzGxRdvQwLmPqSzTkVbNhJk'
    const doc = `mail ${url} soon\nnext`
    const view = render(doc, open)
    const badge = view.contentDOM.querySelector<HTMLElement>('[data-href]')!
    badge.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }))
    expect(open).toHaveBeenCalledWith(url)
    expect(view.state.doc.toString()).toBe(doc)

    view.dispatch({ selection: EditorSelection.cursor(2) })
    expect(lineTexts(view)[0]).toBe(`mail ${url} soon`)
  })

  it('a bare URL inside code stays raw', () => {
    const doc = '`https://github.com/wabarurse/twozero2`\n\n```\nhttps://claude.ai/chat/abc\n```\nnext'
    const view = render(doc)
    expect(view.contentDOM.querySelector('.cm-app-link')).toBeNull()
    expect(view.state.doc.toString()).toBe(doc)
  })
})
