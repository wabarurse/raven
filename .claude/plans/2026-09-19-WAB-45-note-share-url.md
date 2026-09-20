---
id: WAB-45
date: 2026-09-19
primitives: [chi-router, go-html-rendering, electron-clipboard]
builds_on: [WAB-192, WAB-194]
gotchas:
  - "Go's regexp is RE2: no lookahead. The exporter's `_em_` rule `(^|[^\\w])_([^_\\n]+)_(?=[^\\w]|$)` becomes a captured trailing boundary that is re-emitted."
  - "`html.EscapeString` writes `&#34;`, not `&quot;`, so the image-title pattern (`\"open:…\"` PDF marker) must accept both — inline rules run AFTER escaping, exactly as the TS exporter does."
  - "Math is the one deliberate divergence from the desktop exporter: it borrows the editor's parser to emit MathML, which needs a DOM. Server-side `$x$` renders the literal formula in a code span."
  - "The share route must live OUTSIDE `/api`: every handler under `/api` writes the `{data}` JSON envelope, and a browser following a pasted link needs HTML, including for its errors."
  - "No auth exists anywhere in this API, so a note link resolving `[[wikilinks]]` to other notes' share pages opens no door the API did not already leave open."
---

# WAB-45 — notes url

Linear: https://linear.app/wabarurse/issue/WAB-45/notes-and-hnotes-url
Branch: `Feat/url`

## Context
"Since every note and hnote is a uuid, whats the easiest way to essentially 'copy link' and open it
on the web as a view only version… the same ui as the desktop app." Scope was cut to **notes only**
mid-ticket at the user's request; hnotes are not covered.

The uuid is the share token — nothing new is stored, no share record, no expiry. `API_PUBLIC_BASE_URL`
is already the externally reachable origin, so the link is just that origin plus the note's id.

## Approach
- `backend/internal/share/` (new package, no new Go dependency):
  - `markdown.go` — a port of `markdownToHtml` (desktop/src/renderer/src/lib/exportNotePdf.ts) so the
    web view renders the same dialect the app writes: headings, per-line `<br />` paragraphs (WAB-194),
    fences, inline code, quotes, callouts, rules, tables, task checkboxes, footnotes, emphasis,
    attachments with `|WxH` sizes (WAB-192), wikilinks and `![[embeds]]`.
  - `index.go` — resolves `[[Title]]` / `[[note:id]]` / frontmatter aliases the way `buildNoteIndex`
    does: a name only resolves when exactly one note answers to it. Resolved links point at the
    target's own share page, unresolved ones stay inert text.
  - `page.go` — the HTML shell and the CSS, transcribed from the workspace palette
    (`components/notes/workspace.css`) and the editor typography in `styles/global.css`:
    `#1e1e1e` / `#dadada` / `#a88bfa`, 15px/1.75 iA Writer stack, 700px readable column.
  - `handler.go` — `GET /share/note/{id}`, mounted at the root. `no-cache`, `noindex`, and an HTML
    error page (a malformed id in a pasted link is a dead link → 404, not a 400).
  - Frontmatter is stripped; the note body is escaped before any inline rule runs.
- Desktop: `lib/shareLinks.ts` (`shareNoteUrl`, `copyNoteLink`) and a **Copy link** item in the note
  options dropdown, next to Export PDF. It flushes the editor first, then copies and toasts.

## Outcome
typecheck 0 errors · vitest 35 files / 437 tests green · Playwright 45/45 green (new spec
`note-copy-link.spec.ts`; inverted once to prove it fails) · `go vet ./...` clean, `go test ./...`
green with the new `internal/share` package (34 cases).

Proven live against `docker-compose.local.yml`: created notes over the API, fetched
`/share/note/{uuid}` and got the styled read-only page with resolved wikilinks, an inlined embed,
a rendered table and callout, `<script>` escaped; unknown and malformed ids both 404 with the
styled error page. Screenshotted the page in Electron to confirm it reads as the desktop app.

## Not done
- Hnotes (`/share/hnote/{uuid}`) — cut from scope. The pieces are in place if it comes back: the
  hnote page previews already stream from `/api/hnotes/{id}/pages/{pageId}/blobs/preview`, so the
  page would be a stack of those images.
- PDF attachments degrade to a link instead of the rasterised first page the PDF export renders;
  that path needs a browser.
