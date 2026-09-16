---
id: WAB-231
date: 2026-09-16
primitives: [app-link-registry, codemirror-decoration-extension, electron-playwright-route-stub]
builds_on: [WAB-217, WAB-193, WAB-230]
gotchas:
  - "The badge only renders once the cursor leaves the line (WAB-193 shows link source on the active line): paste, press Enter, then assert `.cm-app-link` — asserting on the cursor's line sees the raw markdown."
  - "A Slack URL carries the channel *id* (`C024BE91L`), never the name, so `#channel` from the URL alone is `#C024BE91L`. Canvases (`/docs/T…/F…`, `/canvas/C…`) have no channel and get the plain `Slack` label."
  - "Match on a parsed `URL` (host + path segments), not one regex per app: `www.` / case / query / fragment handling then lives in `matchAppLink` once, and the old Linear regex cases (slug, `?noRedirect`, `#comment`) still pass."
  - "electron-vite build does NOT regenerate mobile/src/generated/notesHtml.ts; only the root `npm run test:e2e` / `npm run build:mobile-web` do. The regenerated bundle is committed so the mobile WebView gets the badges too."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting). Run the compose loop under `bash -c`."
---

# WAB-231 — detect and style links for more apps in one registry

Linear: https://linear.app/wabarurse/issue/WAB-231/detect-and-style-links-for-more-apps-claude-chatgpt-gemini-notion
Branch: `feature/WAB-231-a`

## Context
WAB-217 special-cased Linear issue URLs: `linearLinks.ts` rewrote a pasted URL to `[WAB-217](url)` and
`linkExtension.ts` asked `parseLinearIssueUrl` per link to add the `.cm-linear-link` badge. The ticket wants the
same for Claude, ChatGPT, Gemini, Notion, Slack, GitHub, Google Drive (Docs/Sheets/Slides/files), Gmail and
Outlook — and all of it in one place instead of one file per app. No auth or title lookups; Linear's existing
title resolution stays where an account exists.

## Approach
- **One registry, `shared/notesEngine/src/appLinks.ts`.** `APP_LINKS` is an ordered list of
  `{ id, name, match(url: URL) → { label, kind?, linear? } | null }`. `matchAppLink(text)` accepts exactly one
  trimmed http(s) URL, normalises the host (lower-case, no `www.`) and returns the first app's match plus the
  original URL. Labels are derived from the URL alone: `owner/repo`, `owner/repo#41` (pull/issues/discussions),
  `owner/repo@6869b45` (commit), `WAB-217`, `#C024BE91L` (Slack channel id), otherwise the app name, with
  Google split into `Google Doc` / `Google Sheet` / `Google Slides` / `Google Drive` (`kind` = doc/sheet/slides/drive).
- **Paste handler = `appLinkExtension({ resolve })`.** Same rules as WAB-217 (empty selection, never inside
  code / an open `[text](` destination): writes `formatAppLink(match)`. Only a match with `linear` info calls
  `resolve`, which upgrades to `[WAB-217: title](url)` as before.
- **Renderer consults the registry.** `linkExtension.ts` calls `matchAppLink(href)` once per link: app links get
  `cm-app-link` + `data-app=<id>` (+ `data-app-kind`), a bare app URL is replaced by an `AppLinkWidget` showing
  the label, an explicit `[text](url)` keeps its text. Linear additionally keeps `cm-linear-link` and
  `data-linear-issue` so WAB-217/WAB-230 specs and any CSS still work.
- **Compat shim.** `linearLinks.ts` is a 2-line re-export (`linearLinkExtension` *is* `appLinkExtension`;
  `parseLinearIssueUrl`, `formatLinearIssueLink`, the `LinearIssue*` types come from `appLinks.ts`).
  `desktop/lib/linearIssues.ts` and the three editor registrations (`components/NotesEngine.tsx`,
  `notes/mobileEntry.tsx`, shared `NotesEngine.tsx`) now import `appLinkExtension` directly.
- **CSS in one block** (`desktop/src/renderer/src/components/notes/notes.css`): `.cm-app-link` base rule reads
  `--app-link-bg / --app-link-fg / --app-link-icon`; one `[data-app="…"]` line per app sets the tint, one sets
  the mask-SVG icon (hand-drawn monochrome marks; Linear's is the WAB-217 one, GitHub's the octocat path).
  Google Doc/Slides override the tint by `data-app-kind`. The old `.cm-linear-link` rules are gone (the class
  stays as an alias on the element).
- **Tests.** `appLinks.test.ts` replaces `linearLinks.test.ts`: a table of 41 URLs → id/label, 27 negatives
  (random URLs, bare hosts, look-alike hosts, two URLs in one paste), the registry order, paste for every row,
  the WAB-217 Linear paste/upgrade/edit-race cases, code/destination stay raw, and rendering (bare → widget,
  explicit keeps text, plain links get no badge, Linear aliases, click opens, cursor line shows source).
  E2E `desktop/e2e/app-link-paste.spec.ts`: paste one URL per app + Enter, badge `data-app=<id>` with the
  label, `data-href`, computed `display:inline-flex`, an SVG mask on `::before` and a tinted background;
  example.com stays a plain link; explicit + bare GitHub links on one line; clicking a badge line reveals the
  raw markdown; SQLite content is `[label](url)` per line.

## Outcome

### Shipped
- `shared/notesEngine/src/appLinks.ts` (new), `appLinks.test.ts` (new, replaces `linearLinks.test.ts`),
  `linearLinks.ts` (shim), `linkExtension.ts`, `index.ts`, `NotesEngine.tsx`
- `desktop/src/renderer/src/components/NotesEngine.tsx`, `notes/mobileEntry.tsx`, `lib/linearIssues.ts`,
  `notes/notes.css`
- `desktop/e2e/app-link-paste.spec.ts` (new); `mobile/src/generated/notesHtml.ts` regenerated
- `.claude/memory-bank.md` WAB-231 bullet. No package script changed.

### Verified (2026-09-16, this worktree, after `make link-deps`)
- `npm run typecheck`: 0 errors. `npm test`: 30 files / 416 tests green (appLinks.test.ts alone: 170).
- `npm run test:e2e` from the root: 38 specs passed, 0 skipped (1.4 min); mobile bundle regenerated
  (`Notes editor 4b7694a4fdb3`). New spec proven red by inverting the `data-linear-issue` assertion
  (`Expected "WAB-999", Received "WAB-231"`), then restored.
- Looked at the spec's screenshot: ten badge lines, each with its mark and tint (Claude orange starburst,
  ChatGPT green knot, Gemini blue sparkle, Notion grey N, Slack pink pinwheel, Linear indigo, GitHub grey
  octocat, Google Doc blue page, Gmail red M, Outlook blue), `other https://example.com/x` as a plain link,
  the clicked GitHub line showing raw `[wabarurse/twozero2#41](…)` source.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, notes, shared, sync green.
- Docker (`bash -c`, `-p wab231a-*`): `backend/docker-compose.local.yml` build + `up -d --wait` → `/health`
  `{"data":{"status":"ok"}}`, log "migrations applied" / "api listening"; `backend/docker-compose.yml` +
  local overlay: same; `docker-compose.dev.yml`: postgres + minio healthy. All `down -v --remove-orphans`;
  `docker compose ls -a` shows no wab231a stacks.

### Not proven
- The mobile WebView was not run (no headless proxy); it ships the same `mobileEntry.tsx` + CSS via the
  regenerated bundle, verified only by the desktop e2e.
- Linear title upgrade with a real account (the lookup is stubbed to 404 here, as in WAB-230); the resolve
  path is covered by the unit test with a fake resolver.
- Light theme: badge colours are the dark-theme tints WAB-217 used; no light-theme override existed before
  and none was added.
- Linear writeback: no connection verified for this issue UUID/project was available, so no `[Branch Log]`
  comment was posted; this file is the branch log.
