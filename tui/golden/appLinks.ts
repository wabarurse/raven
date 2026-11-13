// shared/notesEngine/src/appLinks.ts — which URLs are app links (Notion, Slack, Linear, GitHub),
// the label each gets, and the markdown written for them. The paste handler is CodeMirror's and
// is not ported; the terminal editor calls `matchAppLink` / `formatAppLink` from its own paste.
import { APP_LINKS, formatAppLink, formatLinearIssueLink, matchAppLink, parseLinearIssueUrl } from '../../shared/notesEngine/src/appLinks'

type Cases = { urls: string[]; format: { urls: string[]; texts: (string | null)[] } }

export function appLinks(cases: Cases): unknown {
  return {
    registry: APP_LINKS.map(({ id, name }) => ({ id, name })),
    match: cases.urls.map(raw => {
      const match = matchAppLink(raw)
      return {
        raw,
        match: match && { app: match.app, label: match.label, url: match.url, kind: match.kind ?? null, linear: match.linear ?? null },
        link: match && formatAppLink(match),
        linear: parseLinearIssueUrl(raw),
      }
    }),
    format: cases.format.urls.flatMap(url => {
      const match = matchAppLink(url)
      if (!match) throw new Error(`appLinks: ${url} is not an app link`)
      const ref = parseLinearIssueUrl(url)
      return cases.format.texts.map(text => ({
        url, text, link: formatAppLink(match, text), linear: ref && formatLinearIssueLink(ref, text),
      }))
    }),
  }
}
