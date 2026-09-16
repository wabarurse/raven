// WAB-231 — app links in notes, one registry for every app we use.
//
// Pasting a bare URL of one of these apps into a note writes a tidy markdown
// link `[<label>](url)` so the note stays plain, portable markdown (mobile
// renders it with its markdown view). The label is the most useful short text
// derivable from the URL alone: `owner/repo#41` for GitHub, `WAB-217` for
// Linear, `#C024BE91L` for a Slack channel, otherwise the app name. Rendering
// (`linkExtension.ts`) asks `matchAppLink` whether a link points at an app and
// styles it as a badge: `.cm-app-link[data-app=<id>]` — icon + tint per app in
// `notes.css`. Linear (WAB-217) lives here too; its title lookup through a
// connected account is the one app-specific extra (`resolve`).
//
// Adding an app = one entry in `APP_LINKS` + one CSS block. Nothing else.
import { ensureSyntaxTree, syntaxTree } from '@codemirror/language'
import type { EditorState } from '@codemirror/state'
import { EditorView } from '@codemirror/view'

export type AppLinkId = 'claude' | 'chatgpt' | 'gemini' | 'notion' | 'slack' | 'linear' | 'github' | 'google-drive' | 'gmail' | 'outlook'

export type AppLinkMatch = {
  /** Registry id — the badge's `data-app`. */
  app: AppLinkId
  /** Link text written on paste / shown for a bare URL. */
  label: string
  /** The URL exactly as given (trimmed). */
  url: string
  /** Sub-flavour of the app for a distinct icon/tint (`data-app-kind`), e.g. Google Drive's `doc` / `sheet` / `slides`. */
  kind?: string
  /** Linear only: issue identifier + workspace the title lookup needs. */
  linear?: { workspace: string; identifier: string }
}

export type AppLink = {
  id: AppLinkId
  /** Human name, also the default label. */
  name: string
  /** Everything after `https?://`, already trimmed; return the label (and extras) or null. */
  match: (url: URL) => Omit<AppLinkMatch, 'app' | 'url'> | null
}

type Matched = ReturnType<AppLink['match']>

/** `host` is exactly `domain` or a subdomain of it. */
const hostIs = (host: string, ...domains: string[]) => domains.some((d) => host === d || host.endsWith(`.${d}`))
/** Path split into non-empty segments. */
const segments = (url: URL) => url.pathname.split('/').filter(Boolean)

const LINEAR_ISSUE = /^([A-Za-z][A-Za-z0-9]*-\d+)$/
const SLACK_CHANNEL = /^[CDG][A-Z0-9]{6,}$/i

export const APP_LINKS: readonly AppLink[] = [
  {
    id: 'claude',
    name: 'Claude',
    match(url) {
      if (!hostIs(url.host, 'claude.ai')) return null
      const [area] = segments(url)
      return area && /^(chat|code|share|project|new|artifacts?)$/.test(area) ? { label: 'Claude' } : null
    },
  },
  {
    id: 'chatgpt',
    name: 'ChatGPT',
    match(url) {
      if (!hostIs(url.host, 'chatgpt.com', 'chat.openai.com')) return null
      return segments(url).length ? { label: 'ChatGPT' } : null
    },
  },
  {
    id: 'gemini',
    name: 'Gemini',
    match(url) {
      if (url.host !== 'gemini.google.com') return null
      return segments(url).length ? { label: 'Gemini' } : null
    },
  },
  {
    id: 'notion',
    name: 'Notion',
    match(url) {
      if (!hostIs(url.host, 'notion.so', 'notion.site')) return null
      return segments(url).length ? { label: 'Notion' } : null
    },
  },
  {
    id: 'slack',
    name: 'Slack',
    match(url) {
      if (!url.host.endsWith('.slack.com') || /^(api|slack-files|status|a)\.slack\.com$/.test(url.host)) return null
      const parts = segments(url)
      if (url.host === 'app.slack.com') {
        // app.slack.com/client/T…/C…
        if (parts[0] !== 'client' || !parts[1]) return null
        return { label: parts[2] && SLACK_CHANNEL.test(parts[2]) ? `#${parts[2]}` : 'Slack' }
      }
      // <team>.slack.com/archives/C…/p<ts>  ·  /docs/T…/F… and /canvas/C… (canvases)
      if (parts[0] === 'archives' && parts[1]) return { label: `#${parts[1]}` }
      if ((parts[0] === 'docs' || parts[0] === 'canvas') && parts[1]) return { label: 'Slack' }
      return null
    },
  },
  {
    id: 'linear',
    name: 'Linear',
    match(url) {
      if (url.host !== 'linear.app') return null
      // linear.app/<workspace>/issue/<ID>[/<slug>]  ·  short: linear.app/issue/<ID>
      const parts = segments(url)
      const at = parts[0] === 'issue' ? 0 : parts[1] === 'issue' ? 1 : -1
      if (at < 0) return null
      const workspace = at === 1 ? parts[0] : ''
      const id = parts[at + 1]
      if (!id || !LINEAR_ISSUE.test(id)) return null
      if (workspace && !/^[A-Za-z0-9][A-Za-z0-9_-]*$/.test(workspace)) return null
      const identifier = id.toUpperCase()
      return { label: identifier, linear: { workspace, identifier } }
    },
  },
  {
    id: 'github',
    name: 'GitHub',
    match(url) {
      if (url.host !== 'github.com') return null
      const [owner, repo, area, ref] = segments(url)
      if (!owner || !repo || owner.startsWith('-')) return null
      const slug = `${owner}/${repo.replace(/\.git$/, '')}`
      if ((area === 'pull' || area === 'issues' || area === 'discussions') && ref && /^\d+$/.test(ref)) return { label: `${slug}#${ref}`, kind: area === 'pull' ? 'pull' : 'issue' }
      if (area === 'commit' && ref && /^[0-9a-f]{7,40}$/i.test(ref)) return { label: `${slug}@${ref.slice(0, 7)}`, kind: 'commit' }
      return { label: slug }
    },
  },
  {
    id: 'google-drive',
    name: 'Google Drive',
    match(url) {
      const parts = segments(url)
      if (url.host === 'docs.google.com') {
        // docs.google.com/<type>/[u/<n>/]d/<id>/…
        const p = parts[1] === 'u' ? [parts[0], ...parts.slice(3)] : parts
        if (p[1] !== 'd' || !p[2]) return null
        if (p[0] === 'document') return { label: 'Google Doc', kind: 'doc' }
        if (p[0] === 'spreadsheets') return { label: 'Google Sheet', kind: 'sheet' }
        if (p[0] === 'presentation') return { label: 'Google Slides', kind: 'slides' }
        return null
      }
      if (url.host === 'drive.google.com') {
        // drive.google.com/file/d/<id>  ·  /drive/[u/<n>/]folders/<id>  ·  /open?id=<id>
        if (parts[0] === 'file' && parts[1] === 'd' && parts[2]) return { label: 'Google Drive', kind: 'drive' }
        if (parts[0] === 'drive' && parts.includes('folders')) return { label: 'Google Drive', kind: 'drive' }
        if (parts[0] === 'open' && url.searchParams.get('id')) return { label: 'Google Drive', kind: 'drive' }
        return null
      }
      return null
    },
  },
  {
    id: 'gmail',
    name: 'Gmail',
    match(url) {
      if (url.host !== 'mail.google.com') return null
      // mail.google.com/mail/[u/<n>/]#<box>/<id>
      const parts = segments(url)
      if (parts[0] !== 'mail') return null
      const rest = parts[1] === 'u' ? parts.slice(3) : parts.slice(2)
      return rest.length || url.hash.length > 1 ? { label: 'Gmail' } : null
    },
  },
  {
    id: 'outlook',
    name: 'Outlook',
    match(url) {
      if (!/^outlook\.(live|office|office365)\.com$/.test(url.host)) return null
      const parts = segments(url)
      return parts[0] === 'mail' && parts.length > 1 ? { label: 'Outlook' } : null
    },
  },
]

const APP_BY_ID = new Map(APP_LINKS.map((app) => [app.id, app]))
export const appLink = (id: AppLinkId): AppLink => APP_BY_ID.get(id)!

/** A single http(s) URL of a registered app → its match, else null. */
export function matchAppLink(raw: string): AppLinkMatch | null {
  const text = raw.trim()
  if (!text || /\s/.test(text) || !/^https?:\/\//i.test(text)) return null
  let url: URL
  try {
    url = new URL(text)
  } catch {
    return null
  }
  // Hosts compare lower-case and without a leading `www.`; `url.href` is never used.
  url.hostname = url.hostname.toLowerCase().replace(/^www\./, '')
  for (const app of APP_LINKS) {
    const m: Matched = app.match(url)
    if (m) return { app: app.id, url: text, ...m }
  }
  return null
}

/** `[label](url)`, or `[text](url)` with brackets escaped. */
export function formatAppLink(match: AppLinkMatch, text?: string | null): string {
  const clean = (text ?? '').replace(/\s+/g, ' ').trim().replace(/[[\]]/g, (c) => `\\${c}`)
  return `[${clean || match.label}](${match.url})`
}

// ---- Linear extras (WAB-217): title lookup through a connected account ----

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

/** `https://linear.app/<ws>/issue/<ID>[/<slug>][?…][#…]` → its parts, else null. */
export function parseLinearIssueUrl(raw: string): LinearIssueRef | null {
  const m = matchAppLink(raw)
  if (!m?.linear) return null
  return { workspace: m.linear.workspace, identifier: m.linear.identifier, url: m.url }
}

/** `[WAB-217](url)` or, with a title, `[WAB-217: title](url)`. */
export function formatLinearIssueLink(ref: LinearIssueRef, title?: string | null): string {
  const clean = (title ?? '').replace(/\s+/g, ' ').trim().replace(/[[\]]/g, (c) => `\\${c}`)
  const text = clean ? `${ref.identifier}: ${clean}` : ref.identifier
  return `[${text}](${ref.url})`
}

// ---- paste handler ----

export type AppLinkOptions = {
  /** Linear only: looks the issue up through the connected accounts (backend). Without it links keep the identifier. */
  resolve?: LinearIssueResolver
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

/** Paste of a single app URL (empty selection) → `[label](url)`; Linear links then pick up their title. */
export function appLinkExtension(options: AppLinkOptions = {}) {
  const { resolve } = options
  return EditorView.domEventHandlers({
    paste(event, view) {
      const text = event.clipboardData?.getData('text/plain') ?? ''
      const match = matchAppLink(text)
      if (!match) return false
      const { from, to } = view.state.selection.main
      if (pasteMustStayRaw(view.state, from)) return false
      event.preventDefault()
      const link = formatAppLink(match)
      view.dispatch({
        changes: { from, to, insert: link },
        selection: { anchor: from + link.length },
        scrollIntoView: true,
        userEvent: 'input.paste',
      })
      if (!resolve || !match.linear) return true
      const ref: LinearIssueRef = { ...match.linear, url: match.url }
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
