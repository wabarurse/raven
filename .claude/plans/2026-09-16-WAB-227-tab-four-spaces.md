---
id: WAB-227
date: 2026-09-16
primitives: [codemirror-keymap-extension]
builds_on: [WAB-44]
gotchas:
  - "The Tab/Shift-Tab commands used to read CodeMirror's `indentUnit` facet, whose default is TWO spaces and which nothing in strata-editor or the app ever set. A test that builds a bare `EditorState` without `listIndentKeymap()` therefore saw 2-space tabs; the width is now a constant so the commands behave the same everywhere."
  - "`listIndentKeymap()` now returns an array (keymap + `indentUnit.of`), not a single `Prec.high(...)` value. Anything that spreads or wraps it must accept an `Extension` array (it already did in NotesEngine.tsx)."
---

# WAB-227 — a tab should be 4 spaces

Linear: https://linear.app/wabarurse/issue/WAB-227/a-tab-should-be-4-spaces
Branch: `feature/WAB-227-a`

## Context

The supplied authoritative snapshot (issue `bf23c8ca-65d8-4962-a912-971b9076edd5`, project
`6605b267-97a6-4c8f-9035-375a41cdca98`) has the title "a tab should be 4 spaces" and an empty
description. No Linear context or environment credentials were fetched, and no Linear writeback
was performed (no connection verified for this issue UUID and project was available).

Since WAB-44 the note editor claims Tab and Shift-Tab (`shared/notesEngine/src/listIndentExtension.ts`):
Tab nests a bullet or inserts an indent on a plain line, Shift-Tab un-nests. Both commands read
the width from CodeMirror's `indentUnit` facet. Nothing in strata-editor, `NotesEngine.tsx` or
`EditorSurface.tsx` ever configured that facet, so the editor used CodeMirror's default of two
spaces. The ticket asks for four.

## Approach

- `INDENT_UNIT = '    '` is exported from `listIndentExtension.ts`. Both `indentListItemOrInsertTab`
  and `dedentListItem` use it directly instead of the facet, so a tab is four spaces regardless of
  how the surrounding editor is configured.
- `listIndentKeymap()` additionally returns `indentUnit.of(INDENT_UNIT)` so CodeMirror's own
  indentation (e.g. `insertNewlineAndIndent` inside fenced code) agrees with the Tab key.
- Shift-Tab still removes a single leading `\t`, or up to four leading spaces, or whatever shorter
  run of spaces exists. Notes written under the old two-space indent therefore un-nest with one
  Shift-Tab, and an eight-space line goes back exactly one level.
- Both desktop and mobile get the change: mobile embeds the same DOM editor through the generated
  `mobile/src/generated/notesHtml.ts`, which `pretest:e2e` rebuilds (`scripts/build-mobile-web.mjs`).

Files touched:
- `shared/notesEngine/src/listIndentExtension.ts` — constant, commands, keymap extension.
- `shared/notesEngine/src/listIndentExtension.test.ts` — WAB-44 expectations moved to four spaces;
  new `WAB-227` block (constant, bare-state Tab, nest/un-nest round trip, legacy two-space and
  eight-space dedent, facet published by `listIndentKeymap()`, real-`EditorView` keydown).
- `desktop/e2e/list-tab.spec.ts` — expects four spaces on the plain line and the bullet, and adds a
  second Tab (eight spaces) followed by Shift-Tab (back to four) against the built app.
- `mobile/src/generated/notesHtml.ts` — regenerated bundle.

## Outcome

Shipped: Tab inserts four spaces on a plain line and nests a list item by four spaces; Shift-Tab
removes one four-space level.

Verified (all from the repo root, worktree `feature/WAB-227-a`):
- `npm run typecheck` — 0 errors.
- `npm test` — 29 files / 222 tests green (27 in `listIndentExtension.test.ts`, 23 of which were
  red before the implementation).
- `npm run test:e2e` — builds `desktop/out/` and the mobile bundle, then Playwright drives the
  hidden Electron app. `list-tab.spec.ts` creates a note with "+ New", types `plain`, presses Home
  then Tab and reads `    plain` from the rendered `.cm-line`; then types a `- item-<token>` bullet,
  presses Tab (4 spaces), Shift-Tab (0), Tab (4), Tab (8), Shift-Tab (4) and finally reads the
  4-space nested markdown back from the SQLite mirror via `window.sync.db`. No page errors, no
  unexpected console errors. Before the fix this spec failed on the first `    plain` assertion.
- `go vet ./...` clean; `go test ./...` green for the five packages that have tests.
- Docker: `backend/docker-compose.local.yml`, `backend/docker-compose.yml` (+ local override for
  credentials) and `docker-compose.dev.yml` each built, came up healthy with `--wait`, answered
  `/health` with `{"data":{"status":"ok"}}` where an API is part of the stack, and were torn down
  with `down -v`. The backend is untouched by this ticket; the runs prove the images still build.

Not proven: the mobile app itself was not launched (no headless proxy). The regenerated notes
bundle is exercised only by `mobile-web-bundles.spec.ts` (boots the bundle, bridge round trip),
not by pressing Tab inside it. A literal `\t` character already present in a note still renders
at CodeMirror's default `tabSize` (4), which matches the ticket, but no test asserts it.
