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
  - "The shared graph must hide names in the PAYLOAD, not just on the canvas: it ships node counts and index pairs only. Sending uuids would have let a viewer paste one into /share/note/{id}."
  - "`desktop/v2` (Svelte + Tauri) landed on main AFTER this branch was cut, so the first pass only wired v1. Porting it needed `git merge origin/main` into `Feat/url` first."
  - "A v2 file importing `@v1/lib/*` drags in that module's whole import graph. Importing the copy actions pulled v1's `api/client.ts`, whose `window.testApiBaseUrl` global is not declared in v2's tsconfig — svelte-check failed. The shared module has to be dependency-free; the clipboard half lives per app."
  - "Main moved again mid-PR (WAB-243, #50): the v2 screens became `shared/ui/src/features/**` shared with the new Capacitor mobile app. Git's rename detection carried the Copy link edits across, but `shareLinks.ts` was left behind in `desktop/v2/src/lib/` while its neighbours (config/platform/toast) moved — it had to be moved to `shared/ui/src/lib/` by hand or the screens' `../../lib/shareLinks` import resolved to nothing."
  - "A worktree's `mobile/node_modules` symlink points at the main checkout's PRE-Capacitor install (no svelte-check). Replace the symlink with a local `npm install`; never `npm install` THROUGH it, that writes into the user's main checkout."
  - "d3's many-body form is `w = strength * alpha / distanceSquared` then `vx += dx * w` with dx pointing at the OTHER node. Writing `vx -= dx * w` inverts the repel into an attraction and every node collapses into one clump — how the first graph render looked."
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
- Desktop, both apps. `desktop/src/renderer/src/lib/shareLinks.ts` is the whole shared contract and
  is **dependency-free** (paths, URL builders and the three user-facing messages), because v2
  imports it through `@v1/*` and anything it imports comes along. The clipboard half is per app:
  v1's `lib/copyShareLink.ts` (`navigator.clipboard` + sonner) and v2's `src/lib/shareLinks.ts`
  (`platform().copyText` + v2's toaster, base from `apiBaseUrl()` so Settings → Server wins) —
  the same split as `exportNotePdf`.
- **Copy link** sits next to Export PDF in the note options menu and beside Recenter in the graph
  header, in v1 (`NoteScreen.tsx`, `GraphScreen.tsx`) and in the shared Svelte UI
  (`shared/ui/src/features/notes/NoteScreen.svelte`, `.../graph/GraphScreen.svelte`, rendered by
  desktop v2). It flushes the editor first, then copies and toasts. The Svelte half lives at
  `shared/ui/src/lib/shareLinks.ts`, so the Capacitor mobile app can reach it — mobile has its own
  screens and no Copy link entry yet.

### The graph link (follow-up in the same ticket)
`GET /share/graph` shows the shape of the whole vault with every note name hidden.
- `share/graph.go` reduces the notes to `{notes, missing, edges}` — node COUNTS and index pairs,
  nothing else. There is no title, no uuid and no text in the payload, so there is nothing on the
  page to read a name out of and no id to paste back into `/share/note/{id}`.
- It mirrors the desktop graph's Notes scope at the defaults (`shared/graph/src/model.ts`):
  note-to-note references only (tags, attachments and `links`-table relationships are out of scope),
  unresolved link targets kept as their own dimmer nodes, self-links and duplicate edges dropped,
  and orphans hidden — the desktop default hides them too.
- `assets/graph.js` (go:embed, inlined) is a ~150-line hand-rolled port of what
  `shared/graph/src/core/ForceGraph.tsx` draws over react-force-graph/d3-force: the same force
  constants (repel 240, link distance 30, velocityDecay .4, 300-tick alpha decay, the
  `cohesion.ts` gravity), the same palette (`#b3b3b3` note, `#666` missing, `#a88bfa` hover),
  the same `max(2, sqrt(val) * 1.7)` radius, link colours, hover dimming, drag, zoom and
  zoom-to-fit. Hand-rolling it keeps a megabyte of bundled React out of the Go binary; the
  alternative was committing `graphHtml.ts`-style output into `backend/`.
- Desktop: a **Copy link** button in the graph header (`GraphScreen`), `copyGraphLink()`.

## Outcome
Root: typecheck 0 errors · vitest 32 files / 421 tests · Playwright 41/41 (new
`desktop/e2e/note-copy-link.spec.ts`, two tests; the counts dropped when #50 moved specs out).
v2 (`desktop/v2` + `shared/ui`): svelte-check 0/0 · vitest 6 files / 28 tests (new
`shared/ui/src/lib/shareLinks.test.ts`) · `cargo test` 22 passed · Playwright 48/48 (new
`desktop/v2/e2e/note-copy-link.spec.ts`, two tests, inverted once to prove it fails).
Mobile (Capacitor, after the #50 merge): svelte-check 0/0 · vitest 8 tests · Playwright 12/12.
Backend: `go vet ./...` clean, `go test ./...` green with the new `internal/share` package.

Proven live against `docker-compose.local.yml`: created notes over the API, fetched
`/share/note/{uuid}` and got the styled read-only page with resolved wikilinks, an inlined embed,
a rendered table and callout, `<script>` escaped; unknown and malformed ids both 404 with the
styled error page. Seeded 17 cross-linked notes plus one orphan and fetched `/share/graph`: the
payload was `{"notes":16,"missing":1,"edges":[…]}` with no title or uuid anywhere in the response,
the orphan gone. Screenshotted both pages in Electron — the note reads as the desktop app, and the
graph settles into the same spread, degree-sized, label-free layout the desktop draws.

## Not done
- The graph link has no settings: it is the global notes graph at the desktop defaults. Focus,
  depth, groups, tags and attachments stay in the app.
- Hnotes (`/share/hnote/{uuid}`) — cut from scope. The pieces are in place if it comes back: the
  hnote page previews already stream from `/api/hnotes/{id}/pages/{pageId}/blobs/preview`, so the
  page would be a stack of those images.
- PDF attachments degrade to a link instead of the rasterised first page the PDF export renders;
  that path needs a browser.
