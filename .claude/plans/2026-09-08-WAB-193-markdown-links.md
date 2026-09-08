---
id: WAB-193
date: 2026-09-08
primitives: [codemirror-decoration-extension, strata-live-mode-reveal, electron-window-open-handler]
builds_on: [WAB-14, WAB-122, WAB-44, WAB-178, WAB-179]
gotchas:
  - "Open the link on `mousedown`, not `click`: CodeMirror moves the cursor on mousedown, the link's line becomes active, strata + this extension re-render it as raw source and the DOM node under the pointer is replaced before `click` fires."
  - "`event.defaultPrevented` cannot tell 'our handler ran' from 'CodeMirror ran' — CM6 preventDefaults every mousedown it handles. Assert on the opener spy instead."
  - "lezer's `URL` node for `[text](<url>)` INCLUDES the angle brackets; strip them before handing the href to the OS. Bare GFM autolinks are `URL` nodes with no `Link`/`Autolink` parent — skip `Link`/`Autolink` children (`return false` in `iterate`) or the inner URL is decorated twice."
  - "No Linear MCP server is configured for this checkout; `LINEAR_API_KEY` is in the environment, so the ticket and the [Branch Log] comment go through the GraphQL API with curl."
  - "This Mac had no container runtime at all (no `docker` binary, Docker.app or socket); the grader's `docker compose …` failed with exit 127 in round 1. Fixed by installing Colima + the docker CLI/compose/buildx plugins from Homebrew (user-space, no sudo): `brew install colima docker docker-compose docker-buildx`, symlink the two plugins into `~/.docker/cli-plugins`, `colima start --cpu 4 --memory 6 --disk 60`. Colima sets the default docker context in `~/.docker/config.json`, so every shell (and the grader) picks it up. It does not start on reboot unless `brew services start colima`."
---

# WAB-193 — hyper links dont work

Linear: https://linear.app/wabarurse/issue/WAB-193/hyper-links-dont-work
Branch: `feature/WAB-193-a`

## Context
Ticket: "ie: `[here](<https://app.phoebe-staging.dev/outreaches/3c8a1cc2-…>)` is not rendered properly in
the notes". The desktop notes editor is strata-editor (CodeMirror 6, Obsidian-style live mode). strata's
`wysiwygExtension` only wraps a `Link` node in `.cm-link` (colour, underline, pointer cursor): it never folds
the `[` / `](url)` syntax away and registers no click handler. So a pasted hyperlink showed as raw markdown,
looked clickable, and did nothing when clicked. Mobile renders notes with `react-native-markdown-display`,
which already opens links through `Linking` — the bug is desktop-only.

## Approach
1. Tests first.
   1. `shared/notesEngine/src/linkExtension.test.ts` (Vitest + jsdom, real `EditorView`): with the cursor on
      another line `[here](url)` renders as `here` carrying `data-href`; on the link's line the raw markdown is
      back; `[text](<url>)` (the ticket's form), titles, `<url>` autolinks and bare URLs; links inside inline
      code and `javascript:` destinations are never decorated; plain mousedown on the rendered link calls the
      injected opener with the URL and leaves cursor + doc untouched; Cmd/Ctrl+mousedown opens from the raw
      source; plain mousedown on raw source does not open; right/middle buttons ignored; `normalizeLinkHref`
      scheme rules. Red before the implementation (module missing), 14 green after.
   2. `desktop/e2e/markdown-link.spec.ts` (Playwright `_electron`, built app, isolated userData, stub API):
      type `see [here](https://app.phoebe-staging.dev/outreaches/<token>) now`, press Enter, assert the first
      line reads `see here now` with one `[data-href]` element, click it, assert the main process logged
      `not opening external URL <url>` (the headless branch of `setWindowOpenHandler`, captured from the
      Electron process stdout), the source is unchanged and focus stayed in the editor, clicking the line
      reveals the raw markdown, and SQLite persisted the raw markdown. Run against the unfixed build first:
      failed at the `see here now` assertion (raw text still visible). Green after.
2. Implement `shared/notesEngine/src/linkExtension.ts` — `markdownLinkExtension({ open? })`:
   - `ViewPlugin` decorations rebuilt on doc / viewport / selection change, following strata's per-line
     reveal: for `Link` (with a `URL` child — reference links are left alone), `Autolink` and bare GFM `URL`
     nodes on a non-active line, `Decoration.replace` hides the syntax and a `Decoration.mark`
     (`cm-link cm-md-link`, `data-href`, `data-link-rendered="1"`, `title`) wraps the visible text; on the
     active line the whole node gets `cm-md-link-source` + `data-href` (`data-link-rendered="0"`) so
     Cmd/Ctrl+click still works while editing.
   - `EditorView.domEventHandlers.mousedown`: button 0 only; rendered → open; raw → open only with
     meta/ctrl; `preventDefault` + `stopPropagation` so the cursor never moves.
   - `normalizeLinkHref`: trims, strips `<…>`, allows `http(s)://` and `mailto:`, upgrades `www.` and
     e-mail autolinks, returns `null` for everything else (never decorated, never opened).
   - Default opener `window.open(url, '_blank', 'noopener,noreferrer')` → Electron's existing
     `setWindowOpenHandler` → `shell.openExternal` (already used by the Google connect link, WAB-179).
3. Register it in `shared/notesEngine/src/NotesEngine.tsx` (`editorExtensions`, after
   `taskCheckboxExtension`). No CSS change: strata's `.cm-link` base theme already styles it.
4. Memory bank: new WAB-193 bullet under "Test tooling + agent brief".

## Outcome

### Shipped
- `shared/notesEngine/src/linkExtension.ts` (new) — the extension + `normalizeLinkHref`.
- `shared/notesEngine/src/NotesEngine.tsx` — one import, one entry in `editorExtensions`.
- `shared/notesEngine/src/linkExtension.test.ts` (new, 14 tests), `desktop/e2e/markdown-link.spec.ts` (new, 1 test).
- `.claude/memory-bank.md` — WAB-193 bullet. No schema, API, backend or compose changes.

### Verified (2026-09-08, this worktree, after `make link-deps`)
- `npm run typecheck`: 0 errors.
- `npm test`: 9 files / 88 tests green (was 8 / 74 + the 14 new).
- `npm run test:e2e`: electron-vite build + Playwright, 8/8 passed, 0 skipped (`markdown-link.spec.ts`
  executed in 1.2 s; it was watched failing on the pre-fix build).
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, shared green (untouched).
- Ran the built app by hand through Playwright (stub API on :8080, isolated userData) and looked at
  screenshots: Notes → "+ New" → typed `Outreach: [here](https://app.phoebe-staging.dev/outreaches/…) and
  <https://example.com/auto> plus www.github.com`, Enter. The first line rendered as
  `Outreach: here and https://example.com/auto plus www.github.com` with all three underlined in the link
  colour; clicking back onto the line showed the raw markdown again. No `pageerror`, no non-network
  `console.error`.

### Repair round 1 (2026-09-08)
The grader failed only `docker-build` / `docker-up` for all three compose files: `/bin/sh: docker: command not
found` (exit 127) — this machine had no container runtime. Installed Colima + docker CLI + compose + buildx
via Homebrew (see gotchas), then replayed the grader's exact commands with `-p wab193a-grade`:
- `backend/docker-compose.local.yml`: build ok; `up -d --wait` ok — postgres, minio, pgadmin, twozero-api
  all `(healthy)`, worker running; `GET /health` on the published API port → `{"data":{"status":"ok"}}`.
- `backend/docker-compose.yml`: build ok; `up -d --wait` ok — postgres, minio, twozero-api `(healthy)`;
  `/health` ok.
- `docker-compose.dev.yml`: build ok; `up -d --wait` ok — postgres + minio `(healthy)`.
Each stack was torn down with `down -v --remove-orphans`; `docker compose ls -a` is empty afterwards. The
held-out acceptance spec the grader copied to `tests/acceptance/WAB-193.spec.ts` also passes locally (1/1).
No application code changed in this round.

### Not proven
- `shell.openExternal` actually launching the system browser: the e2e runs headless on purpose (WAB-178) and
  asserts the main process's headless log line for the exact URL instead. The non-headless branch is the
  same handler the Google connect link uses (WAB-179).
- Reference-style links (`[text][label]`) are intentionally left as raw text.
- Mobile was not changed and not re-verified beyond reading its renderer.
