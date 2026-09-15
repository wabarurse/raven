---
id: WAB-224
date: 2026-09-15
primitives: [codemirror-content-column]
builds_on: [WAB-179, WAB-192, WAB-215]
gotchas:
  - "CodeMirror registers its mouse handlers on `.cm-content` only. Anything that narrows `.cm-content` (max-width + margin auto) turns the editor's side margins into a dead zone where clicks move nothing; keep the column as padding of a full-width `.cm-content`."
  - "Synthetic Playwright clicks INSIDE the text column were character-accurate in every content/focus/remount/image scenario probed, so the bug is not hit-testing. Reproduce with a click a few px past the end of a wrapped row (that lands in the margin), not mid-row."
  - "Live-mode clicks on a formatted line legitimately reflow after the click (hidden `**`/`[`/`](url)` marks come back on the active line): the cursor stays on the clicked character, which may then draw on another row. Comparing against `caretRangeFromPoint` AFTER the click measures the new layout, not a bug."
  - "In a worktree `desktop/node_modules` is a symlink into the main checkout; Vite's `server.fs.allow` must include the REAL path or `?raw` imports (pdf.js worker in exportNotePdf.test.ts) fail with `Denied ID` and `npm test` reports a failed file."
  - "The playwright `_electron` build in a hidden window still opens `https://` links via the link extension's mousedown; the main process only logs them when headless (`[main] headless: not opening external URL`), so a probe that clicks link text is safe but never places the cursor there."
---

# WAB-224 — cursor issue

Linear: https://linear.app/wabarurse/issue/WAB-224/cursor-issue
Branch: `feature/WAB-224-a`

## Context

The supplied authoritative snapshot (issue `7e8a2562-76af-4e29-9ea6-a1f860ed649b`, project
`6605b267-97a6-4c8f-9035-375a41cdca98`) reports: "cant move cursor using the mouse to a natural
new line which means a new line created by a lack of horizontal space, not a new line created by
an enter key press." No Linear context or environment credentials were fetched.

## Diagnosis

The note body (`desktop/src/renderer/src/components/notes/notes.css`) rendered `.cm-content`
as a centred column (`max-width: 700px; width: calc(100% - 64px); margin: 0 auto`) inside a
full-width `.cm-scroller`. CodeMirror only listens for `mousedown` on `.cm-content`, so a click
beside the column hits the scroller and does nothing (or, depending on Chromium's native
fallback, lands the caret on an adjacent line). A soft-wrapped row fills the whole column, so
the natural "click after the end of this line" click lands in that dead zone; an Enter-made line
is short, so the same click hits the column and works. That is exactly the asymmetry the ticket
describes. The same dead zone exists left of the column, so "click before the start of a wrapped
row" failed too.

Ruled out with probes against the built app (Playwright `_electron`, hidden window, DPR 2 and a
visible window once): mid-row clicks on plain, list, task, heading, quote, bold, italic, code,
highlight, tag and mixed lines in every focus state (editor focused on another line / same line,
title input, sidebar, blurred), immediately after a note remount, after a cold start, and below
a late-loading image embed were all character-accurate. Caret affinity at wrap points (start of
row N vs end of row N-1) is enforced correctly by @codemirror/view 6.43.1. The upstream changelog
up to 6.43.11 lists no relevant regression.

## Approach

- `notes.css`: the column becomes horizontal padding of a full-width `.cm-content`:
  `padding: 12px max(32px, calc((100% - 700px) / 2)) 35vh; width: 100%`. The text box is
  identical (min(100% − 64px, 700px), centred, same 32px gutters; 20px on ≤600px screens) so
  lines, block widgets, callout backgrounds, the inline title and image embeds lay out exactly as
  before, but the margins now belong to `.cm-content`. CodeMirror's `posAtCoords` resolves a
  margin click to the nearest position on the clicked row, so a click past the end of a wrapped
  row puts the cursor at that row's end (assoc −1, caret drawn on that row) and a click before
  its start puts it at the row's start. Drag-select, shift-click and double-click in the margin
  now go through CodeMirror's own mouse selection as well. Nested transclusion editors keep
  their own `padding: 0` override. The mobile WebView shares this stylesheet through the
  regenerated `mobile/src/generated/notesHtml.ts`, so margin taps behave the same there.
- `desktop/e2e/wrapped-line-cursor.spec.ts`: builds a note with a 45-word paragraph that
  wraps to ≥3 rows, and for every wrapped row clicks 24px past its end and 24px before its
  start (after parking the cursor on line 1 so a no-op is detectable), asserting the selection
  head equals what a click on the row's last/first character gives and that the caret is drawn
  on that row. Then types after a margin click and checks the persisted note through
  `window.sync.db`. It failed on the unfixed build (last wrapped row: caret drawn on the next
  line) and passes with the fix; the caret-row assertion was inverted once, seen red, restored.
- `desktop/vitest.config.ts` needed `server.fs.allow` to list the real path of `node_modules`
  (in a linked worktree the symlink target is outside the repo root and the pdf.js worker
  `?raw` import in `exportNotePdf.test.ts` was refused with `Denied ID`). The same fix landed on
  main from WAB-226 while this branch was open; the rebase onto main takes main's version, so
  this branch no longer touches that file.

No unit (jsdom) test was added: the defect is pointer hit-testing against real layout, which
jsdom cannot represent; the e2e spec is the regression test.

## Outcome

- `make link-deps` completed; `npm run typecheck`: 0 errors.
- Rebased onto main (`96d4715`, WAB-226) before publishing: `desktop/vitest.config.ts`
  conflicted because both branches added the same `fs.allow` entry; main's copy was taken.
  After the rebase: `npm run typecheck` 0 errors; `npm test` 28 files / 203 tests passed, 0
  unhandled errors (28 / 201 before the rebase, 1 failed file before the fs.allow fix);
  `npm run test:e2e` 30 passed, 0 skipped (29 before main added `sync-conflict.spec.ts`);
  `go vet` clean and the five Go test packages green. The compose files did not change on
  main, so the container runs below were not repeated.
- `npm run test:e2e` (electron-vite build + mobile web bundle, then Playwright against the built
  app): 29 passed, 0 skipped, including the new spec. One earlier full run failed
  `notes-core.spec.ts` "compact workspace…" with a strict-mode collision on two "Beta" file rows
  (a second `Projects/Beta` note created by the quick switcher before any layout assertion);
  that run and one immediate rerun failed the same way, then the pristine-HEAD build passed,
  and the final build passed the spec five times in a row plus the full suite. It is recorded
  here as a transient not reproduced with the shipped code. The same test's title-alignment
  assertion was updated to measure against a `.cm-line` (the text column) instead of the now
  full-width `.cm-content`.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, notes,
  shared, sync test packages green (this ticket changes no backend code).
- Screenshot of the built app after the spec: the column is still centred at 700px, the `X`
  typed after a margin click sits at the end of the clicked wrapped row.
- Containers (Colima docker, unique `wab224a-*` project names, ephemeral ports, all torn down
  with `down -v --remove-orphans`): `backend/docker-compose.local.yml` standalone,
  `backend/docker-compose.yml` + local override, `backend/docker-compose.yml` standalone and
  `docker-compose.dev.yml` each built and passed `up -d --wait`; every backend stack answered
  `/health` with `{"data":{"status":"ok"}}` and reported postgres, minio and twozero-api healthy;
  the dev stack's postgres and minio came up. These use the local-only defaults and do not
  cover Dokploy's external network or production secrets. (A first attempt from a background
  shell exited 127 because `docker` lives in `~/.local/bin`, which that shell lacked; the loop
  was rerun under bash with that path.)

Not proven: a physical mouse on a visible window (only Playwright's Chromium input events,
which follow the same path as real input, plus one visible-window run of the probe), the iOS /
Android WebView tap path, Windows/Linux Electron, and the CodeMirror line-length estimate for
lines outside the viewport, which now sees the full content width rather than the 700px
column (only affects height estimates for unmeasured lines in very long notes).

Linear writeback was not performed: no connection was verified for the supplied issue UUID and
project. This repository file is the branch log. PR creation is reserved for the runner.
