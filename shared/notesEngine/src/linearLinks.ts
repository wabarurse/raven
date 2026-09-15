// WAB-217 — Linear issue links in notes.
//
// Pasting `https://linear.app/<workspace>/issue/<ID>/<slug>` into a note is
// detected and written as a tidy markdown link, `[WAB-217](url)`, so the note
// stays plain, portable markdown (mobile renders it with its markdown view).
// If a Linear account is connected the backend resolves the issue and the
// link text becomes `[WAB-217: <title>](url)`. Rendering (the badge styling and
// the identifier shown for a bare URL) lives in `linkExtension.ts`, which asks
// `parseLinearIssueUrl` whether a link points at Linear.
import { ensureSyntaxTree, syntaxTree } from '@codemirror/language'
import type { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'

export type LinearIssueRef = {
  /** Workspace URL key: the `linear.app/<workspace>/…` segment ('' for a short link). */
  workspace: string
  /** Upper-cased issue identifier, e.g. `WAB-217`. */
  identifier: string
  /** The URL exactly as pasted. */
  url: string
}

/** What `GET /api/connections/linear/issues/{identifier}` returns. */
export type LinearIssue = {
  identifier: string
  title: string
  url: string
  state: string
  workspace: string
}

export type LinearIssueResolver = (ref: LinearIssueRef) => Promise<LinearIssue | null | undefined>

export type LinearLinkOptions = {
  /** Looks the issue up through the connected Linear accounts (backend). Optional: without it links keep the identifier only. */
  resolve?: LinearIssueResolver
}

const ISSUE_URL = /^https?:\/\/linear\.app\/(?:([A-Za-z0-9][A-Za-z0-9_-]*)\/)?issue\/([A-Za-z][A-Za-z0-9]*-\d+)(?:\/[^\s?#]*)?(?:\?[^\s#]*)?(?:#\S*)?$/

/** `https://linear.app/<ws>/issue/<ID>[/<slug>][?…][#…]` → its parts, else null. */
export function parseLinearIssueUrl(raw: string): LinearIssueRef | null {
  const url = raw.trim()
  const m = ISSUE_URL.exec(url)
  if (!m) return null
  return { workspace: m[1] ?? '', identifier: m[2].toUpperCase(), url }
}

/** `[WAB-217](url)` or, with a title, `[WAB-217: title](url)`. */
export function formatLinearIssueLink(ref: LinearIssueRef, title?: string | null): string {
  const clean = (title ?? '').replace(/\s+/g, ' ').trim().replace(/[[\]]/g, (c) => `\\${c}`)
  const text = clean ? `${ref.identifier}: ${clean}` : ref.identifier
  return `[${text}](${ref.url})`
}

// Where a pasted URL must stay a URL: code, and the destination of a link or
// image the user is in the middle of writing.
const LEAVE_ALONE = new Set(['InlineCode', 'FencedCode', 'CodeBlock', 'HTMLBlock', 'HTMLTag', 'Link', 'Image', 'URL', 'Autolink', 'LinkTitle'])

function pasteMustStayRaw(state: EditorState, pos: number): boolean {
  if (/\]\($/.test(state.sliceDoc(Math.max(0, pos - 2), pos))) return true
  const tree = ensureSyntaxTree(state, state.doc.length, 50) ?? syntaxTree(state)
  for (let node: ReturnType<typeof tree.resolveInner> | null = tree.resolveInner(pos, -1); node; node = node.parent) {
    if (LEAVE_ALONE.has(node.name)) return true
  }
  return false
}

export function linearLinkExtension(options: LinearLinkOptions = {}) {
  const { resolve } = options
  return EditorView.domEventHandlers({
    paste(event, view) {
      const text = event.clipboardData?.getData('text/plain') ?? ''
      const ref = parseLinearIssueUrl(text)
      if (!ref) return false
      const { from, to } = view.state.selection.main
      if (pasteMustStayRaw(view.state, from)) return false
      event.preventDefault()
      const link = formatLinearIssueLink(ref)
      view.dispatch({
        changes: { from, to, insert: link },
        selection: { anchor: from + link.length },
        scrollIntoView: true,
        userEvent: 'input.paste',
      })
      if (!resolve) return true
      resolve(ref)
        .then((issue) => {
          if (!issue?.title) return
          const upgraded = formatLinearIssueLink(ref, issue.title)
          if (upgraded === link) return
          // The user may have kept editing: find the link where it is now.
          const idx = view.state.doc.toString().indexOf(link)
          if (idx === -1) return
          view.dispatch({ changes: { from: idx, to: idx + link.length, insert: upgraded } })
        })
        .catch(() => {
          /* no account can see it — the identifier link stays */
        })
      return true
    },
  })
}
