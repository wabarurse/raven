// WAB-193 — clickable markdown hyperlinks.
//
// strata-editor only colours a `Link` node; it neither folds the `[`/`](url)`
// syntax away nor reacts to a click, so `[here](https://…)` sat in a note as raw
// text that did nothing. This extension follows strata's live-mode contract
// (reveal the source on the cursor's line, render everywhere else):
//   • `[text](url)`, `<url>` autolinks and bare GFM URLs render as just the link
//     text, marked `.cm-link` with `data-href`, while the cursor is elsewhere;
//   • the raw markdown comes back on the active line so it can be edited;
//   • a plain click on a rendered link opens it, Cmd/Ctrl+click opens it from
//     the raw source too. Opening goes through `open` (default: `window.open`,
//     which Electron's main process routes to the system browser).
import { syntaxTree } from '@codemirror/language'
import type { EditorState, Range } from '@codemirror/state'
import { Decoration, EditorView, ViewPlugin, WidgetType } from '@codemirror/view'
import type { DecorationSet, ViewUpdate } from '@codemirror/view'
import type { SyntaxNode } from '@lezer/common'
import { matchAppLink, type AppLinkMatch } from './appLinks'

export type MarkdownLinkOptions = {
  /** Opens a link the user activated. Defaults to `window.open` in a new context. */
  open?: (url: string) => void
}

/**
 * Turn a markdown destination into something safe to hand to the OS browser:
 * strips `<…>` wrapping and whitespace, upgrades GFM `www.` / e-mail autolinks,
 * and refuses every scheme other than http(s) and mailto (no `javascript:`,
 * `file:` or relative paths — `shell.openExternal` would run those).
 */
export function normalizeLinkHref(raw: string): string | null {
  let href = raw.trim()
  if (href.startsWith('<') && href.endsWith('>')) href = href.slice(1, -1).trim()
  if (!href || /\s/.test(href)) return null
  if (/^(https?:\/\/|mailto:)/i.test(href)) return href
  if (/^www\./i.test(href)) return `https://${href}`
  if (/^[^\s@/:]+@[^\s@/:]+\.[^\s@/:]+$/.test(href)) return `mailto:${href}`
  return null
}

function defaultOpen(url: string): void {
  window.open(url, '_blank', 'noopener,noreferrer')
}

type LinkSpan = {
  from: number
  to: number
  /** The visible text once rendered — `[`/`](url)` fall outside of it. */
  textFrom: number
  textTo: number
  href: string
  /** A bare GFM URL (no `[text]` / `<…>`): the URL itself is the visible text. */
  bare?: boolean
}

// WAB-231: app badges. A link into a registered app (`appLinks.ts`) is marked
// `.cm-app-link` + `data-app=<id>` (icon + tint per app in `notes.css`); a bare
// app URL renders as its label ("wabarurse/twozero2#41", "WAB-217", "Notion")
// instead of the long address. Linear keeps its WAB-217 hooks
// (`.cm-linear-link`, `data-linear-issue`).
function appLinkAttributes(match: AppLinkMatch): Record<string, string> {
  return {
    'data-app': match.app,
    ...(match.kind ? { 'data-app-kind': match.kind } : {}),
    ...(match.linear ? { 'data-linear-issue': match.linear.identifier } : {}),
  }
}

function appLinkClass(match: AppLinkMatch | null): string {
  if (!match) return 'cm-link cm-md-link'
  return `cm-link cm-md-link cm-app-link${match.app === 'linear' ? ' cm-linear-link' : ''}`
}

class AppLinkWidget extends WidgetType {
  constructor(
    readonly href: string,
    readonly match: AppLinkMatch,
  ) {
    super()
  }
  eq(other: AppLinkWidget): boolean {
    return other.href === this.href && other.match.app === this.match.app && other.match.label === this.match.label
  }
  toDOM(): HTMLElement {
    const el = document.createElement('span')
    el.className = appLinkClass(this.match)
    el.dataset.href = this.href
    el.dataset.linkRendered = '1'
    for (const [k, v] of Object.entries(appLinkAttributes(this.match))) el.setAttribute(k, v)
    el.title = this.href
    el.textContent = this.match.label
    return el
  }
  ignoreEvent(): boolean {
    return false
  }
}

function inlineLinkSpan(node: SyntaxNode, state: EditorState): LinkSpan | null {
  const url = node.getChild('URL')
  if (!url) return null // reference-style `[text][label]` — left as-is
  const href = normalizeLinkHref(state.sliceDoc(url.from, url.to))
  if (!href) return null
  const marks = node.getChildren('LinkMark')
  if (marks.length < 2) return null
  const textFrom = marks[0].to
  const textTo = marks[1].from
  if (textTo <= textFrom) return null // `[](url)` has nothing to render
  return { from: node.from, to: node.to, textFrom, textTo, href }
}

function autolinkSpan(node: SyntaxNode, state: EditorState): LinkSpan | null {
  const url = node.getChild('URL')
  if (!url) return null
  const href = normalizeLinkHref(state.sliceDoc(url.from, url.to))
  if (!href) return null
  return { from: node.from, to: node.to, textFrom: url.from, textTo: url.to, href }
}

function bareUrlSpan(node: SyntaxNode, state: EditorState): LinkSpan | null {
  const href = normalizeLinkHref(state.sliceDoc(node.from, node.to))
  if (!href) return null
  return { from: node.from, to: node.to, textFrom: node.from, textTo: node.to, href, bare: true }
}

function buildLinkDecorations(view: EditorView): DecorationSet {
  const { state } = view
  const doc = state.doc
  const cursorLine = doc.lineAt(state.selection.main.head).number
  const ranges: Range<Decoration>[] = []

  const push = (span: LinkSpan) => {
    const active = !state.readOnly && cursorLine >= doc.lineAt(span.from).number && cursorLine <= doc.lineAt(span.to).number
    if (active) {
      // Raw source stays visible; keep it addressable for Cmd/Ctrl+click.
      ranges.push(
        Decoration.mark({
          class: 'cm-md-link-source',
          attributes: { 'data-href': span.href, 'data-link-rendered': '0' },
        }).range(span.from, span.to),
      )
      return
    }
    const app = matchAppLink(span.href)
    if (app && span.bare) {
      ranges.push(Decoration.replace({ widget: new AppLinkWidget(span.href, app) }).range(span.from, span.to))
      return
    }
    if (span.textFrom > span.from) ranges.push(Decoration.replace({}).range(span.from, span.textFrom))
    ranges.push(
      Decoration.mark({
        class: appLinkClass(app),
        attributes: {
          'data-href': span.href,
          'data-link-rendered': '1',
          title: span.href,
          ...(app ? appLinkAttributes(app) : {}),
        },
      }).range(span.textFrom, span.textTo),
    )
    if (span.to > span.textTo) ranges.push(Decoration.replace({}).range(span.textTo, span.to))
  }

  for (const { from, to } of view.visibleRanges) {
    syntaxTree(state).iterate({
      from,
      to,
      enter(node) {
        let span: LinkSpan | null = null
        if (node.name === 'Link') span = inlineLinkSpan(node.node, state)
        else if (node.name === 'Autolink') span = autolinkSpan(node.node, state)
        else if (node.name === 'URL') span = bareUrlSpan(node.node, state)
        else return undefined
        if (span) push(span)
        return false // children (LinkMark, URL, nested emphasis) are covered
      },
    })
  }
  return Decoration.set(ranges, true)
}

const linkPlugin = ViewPlugin.fromClass(
  class {
    decorations: DecorationSet
    constructor(view: EditorView) {
      this.decorations = buildLinkDecorations(view)
    }
    update(update: ViewUpdate): void {
      if (update.docChanged || update.viewportChanged || update.selectionSet || update.state.readOnly !== update.startState.readOnly) {
        this.decorations = buildLinkDecorations(update.view)
      }
    }
  },
  { decorations: (v) => v.decorations },
)

function linkClickHandler(open: (url: string) => void) {
  return EditorView.domEventHandlers({
    mousedown(event) {
      if (event.button !== 0) return false
      const target = (event.target as HTMLElement | null)?.closest?.('[data-href]') as HTMLElement | null
      const href = target?.dataset.href
      if (!target || !href) return false
      const rendered = target.dataset.linkRendered === '1'
      const modifier = event.metaKey || event.ctrlKey
      if (!rendered && !modifier) return false // plain click on raw source = editing
      // Handled on mousedown so the cursor never lands on the line: that would
      // reveal the source and swap the DOM out from under the click.
      event.preventDefault()
      event.stopPropagation()
      open(href)
      return true
    },
  })
}

export function markdownLinkExtension(options: MarkdownLinkOptions = {}) {
  return [linkPlugin, linkClickHandler(options.open ?? defaultOpen)]
}
