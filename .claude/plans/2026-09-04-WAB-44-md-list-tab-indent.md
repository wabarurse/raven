---
id: WAB-44
date: 2026-09-04
primitives: [codemirror-keymap-extension]
builds_on: [WAB-14, WAB-9, WAB-122]
gotchas:
  - "strata-editor binds NO Tab key at all (only defaultKeymap + historyKeymap), so the browser default fires: Tab moves focus out of the editor. Any Tab behaviour must be added as our own keymap in the shared NotesEngine extensions."
  - "The repo had no JS test runner. Vitest lives in desktop/ (the only place with node_modules); its config sets root to the repo root so shared/**/*.test.ts files are picked up, needs server.fs.allow widened to the repo root (Vite only serves under the nearest package root = desktop/), and re-pins the @codemirror/* aliases exactly like electron.vite.config.ts or shared files can't resolve them. tsconfig.web.json also needs a `vitest` path pin for the same reason."
  - "@codemirror/view 6.43 no longer exposes `.cmView` on .cm-content (it is `.cmTile` now). In Playwright read `.cm-line` textContent or the saved row via window.sync.db.all(...) instead of reaching for the EditorView."
  - "An e2e build MUST bake VITE_API_URL to an unreachable port (test:e2e uses http://127.0.0.1:9). With the default localhost:8080 the app found another session's dev backend, pulled its notes into the 'isolated' test DB and pushed test notes out — two stray '  - item' notes ended up on that backend before this was caught."
  - "docker compose (v5.1.1 here) `up -d --wait` FAILS whenever any container has exited, even with code 0. The one-shot `minio-init` service made docker-compose.dev.yml unable to pass `--wait`; bucket creation now lives in MinIO's healthcheck. The MinIO image's built-in `local` mc alias has no credentials — `mc alias set` first."
  - "Compose merges list keys from override files; `ports: !override` is required to REPLACE the prod 5432/9000 host bindings in backend/docker-compose.local.yml. Always pass -p <unique project> for the backend override, and expect contention on docker-compose.dev.yml's fixed `twozero2` project when other sessions run it concurrently."
---

# WAB-44 — md bullet point tab should advance the bullet to the right

Linear: https://linear.app/wabarurse/issue/WAB-44
Branch: `feature/WAB-44-a`

## Context

Ticket: "when you press tab when focused on the text editor area, it should advance the
line, and for bullet points it should move it to the right. similar to the behavior in
obsidian and google docs."

The desktop notes editor is `strata-editor`'s CodeMirror 6 `MarkdownEditor`, wrapped by the
shared `shared/notesEngine/src/NotesEngine.tsx`. strata registers `defaultKeymap` +
`historyKeymap` only; neither binds Tab, so pressing Tab lets the browser move focus to the
next focusable element. Nothing is inserted and bullets never nest.

## Acceptance criteria (derived from the ticket)

1. Tab on a bullet line (`- `, `* `, `+ `, `1. `, `1) `, incl. `- [ ]` tasks) indents that
   line by one indent unit (two spaces, CodeMirror's `indentUnit` default), nesting it under
   the previous item. Cursor keeps its position relative to the text.
2. Shift-Tab on an indented bullet line removes one indent unit (un-nests).
3. Tab on a non-list line inserts the indent unit at the cursor ("advance the line").
4. Tab/Shift-Tab with a multi-line selection indents/dedents every selected line.
5. Tab never moves keyboard focus out of the editor.

## Plan

1. Tests first (Vitest, new to the repo)
   1. Add `vitest` + `jsdom` devDependencies to `desktop/`, a `desktop/vitest.config.ts`
      whose root is the repo root (so `shared/**` tests run) and whose aliases mirror
      `electron.vite.config.ts`, and a `"test": "vitest run"` script.
   2. `shared/notesEngine/src/listIndentExtension.test.ts`: pure `EditorState` tests of the
      commands, plus a jsdom `EditorView` test that dispatches a real `keydown` Tab.
2. Implement `shared/notesEngine/src/listIndentExtension.ts`
   1. `indentListItemOrInsertTab` / `dedentListItem` as `StateCommand`s.
   2. `listIndentKeymap()` → `Prec.high(keymap.of([{key:'Tab'},{key:'Shift-Tab'}]))`.
   3. Register it in `NotesEngine.tsx`'s `editorExtensions`.
3. End-to-end proof against the built Electron app (Playwright `_electron`)
   1. `desktop/e2e/list-tab.spec.ts`: launch `out/main/index.js` with `IS_DEV=true`
      (isolated `twozero-dev.db`), open Notes, create a note, type `- item`, press Tab,
      assert the CodeMirror document now reads `  - item` and focus stayed in the editor.
   2. `"test:e2e": "electron-vite build && playwright test"` so the spec can never run
      against a missing build.
4. Repo hygiene required by the global CLAUDE.md rules
   1. Root `CLAUDE.md` (verification loop in full, invariants, `parallels-score` block) and
      `AGENTS.md` symlink + `link:agents` Makefile target.
   2. Root `.gitignore` for `.parallels/` and `desktop/out`, `desktop/test-results`.
5. Docker proof: `docker-compose.dev.yml` up/down; `backend/docker-compose.yml` with a
   local override (`backend/docker-compose.local.yml`) supplying the external network and
   dummy secrets so it can build and turn healthy on a dev machine.
6. Branch log (this file's Outcome + Linear comment), commit, push. No PR (runner opens it).

## Outcome

### What shipped

- `shared/notesEngine/src/listIndentExtension.ts` (new): `indentListItemOrInsertTab` and
  `dedentListItem` (`StateCommand`s) + `listIndentKeymap()` (`Prec.high` keymap: Tab /
  Shift-Tab). List detection regex `^\s*(?:[-+*]|\d{1,9}[.)])(?:\s|$)` — covers `-`, `*`,
  `+`, `1.`, `1)`, task items; excludes `---` rules and `-5`. Indent amount is CodeMirror's
  `indentUnit` facet (two spaces, the editor default). Both commands return `true` so the
  key is always consumed and focus never leaves the editor.
- `shared/notesEngine/src/NotesEngine.tsx`: registers `listIndentKeymap()` in the editor
  extensions (3-line change). Desktop-only by construction — the mobile editor is a plain RN
  `TextInput` with no Tab key concept, unchanged.
- Tests: `shared/notesEngine/src/listIndentExtension.test.ts` (20 Vitest cases: bullet /
  ordered / task / already-nested / multi-line / plain-line / rule / negative number,
  dedent variants, and jsdom `EditorView` keydown wiring for Tab and Shift-Tab) and
  `desktop/e2e/list-tab.spec.ts` (Playwright `_electron` against the built app).
- Test infrastructure (new to the repo): `desktop/vitest.config.ts`,
  `desktop/playwright.config.ts`, `test` / `test:e2e` scripts, devDeps `vitest`, `jsdom`,
  `@playwright/test`; `desktop/src/main/index.ts` honours `TWOZERO_USER_DATA` so e2e runs
  use a throwaway SQLite mirror; `tsconfig.web.json` pins `vitest`.
- Containers: `docker-compose.dev.yml` folds the bucket bootstrap into MinIO's healthcheck
  (the one-shot `minio-init` container made `up --wait` fail); new
  `backend/docker-compose.local.yml` override makes the prod compose runnable locally
  (project-local network, dummy secrets, 27xxx host ports, healthchecks).
- Repo brief: root `CLAUDE.md` (verification loop, invariants, `parallels-score` block),
  `AGENTS.md` symlink (`make link:agents`), root `.gitignore` (`.parallels/`, dep links),
  Playwright output ignored in `desktop/.gitignore`.

### How it was verified

| Check | Command | Result |
|---|---|---|
| typecheck | `npm --prefix desktop run typecheck` | 0 errors |
| unit | `npm --prefix desktop test` | 20/20 green |
| bundle | `electron-vite build` | ok |
| e2e | `npm --prefix desktop run test:e2e` | 1/1 green, 6 consecutive runs (2 under CPU load) |
| go | `go vet ./... && go test ./...` | ok (no test files exist) |
| docker-build | both compose files | ok |
| docker-up | dev stack `--wait` + `pg_isready` + bucket listed; backend stack `--wait` + `/health` + `POST`/`GET /api/notes` | ok, both torn down with `down -v` |

In the running app (Playwright driving the built Electron bundle, Notes view): clicked
**+ New**, clicked the editor, typed `plain`, Home, Tab → line reads `  plain` and
`document.activeElement` is inside `.cm-content`; select-all, typed `- item`, Tab → `  - item`,
Shift-Tab → `- item`, Tab → `  - item`; the SQLite mirror row for the note reads `  - item`
after the debounced autosave; no `pageerror`, no non-network `console.error`. The spec was
proven able to fail (assertion inverted → red, restored → green). The unit test file was seen
failing before the module existed.

### What is NOT proven

- Ordered-list nesting: Tab indents `2. b` under `1. a` by two spaces; CommonMark needs three
  for a child of an ordered item, so a nested `-` under `1.` renders as a sibling list in
  preview. Obsidian sidesteps this with a 4-column tab. Left at the editor's `indentUnit`
  for the smallest diff; switch to `indentUnit.of('    ')` if this matters.
- Obsidian / Google Docs behaviour was not re-verified online (web search unavailable in this
  session); implemented from the well-known convention.
- Mobile untouched.
- One e2e failure early on (before the API URL was pinned to an unreachable port) had a
  content mismatch on the persisted row that I could not capture; 6/6 passes since, so it is
  attributed to the foreign backend being reachable, not proven.
- Two stray test notes (`  - item`) were pushed to another session's throwaway backend on
  `localhost:8080` before isolation was fixed; deleting them through that API was blocked by
  the permission classifier, so they are still there.
- `docker-compose.dev.yml` is a fixed-name shared project; my `down -v` may have removed
  another session's concurrently created dev volumes. (Superseded by the rebase below: main's
  version now has no fixed container names and ephemeral ports.)

### Rebase onto main (2026-09-04, after WAB-122 / WAB-118 / WAB-123 merged)

WAB-122 landed the same infrastructure this ticket had built independently — root `CLAUDE.md`
+ `AGENTS.md`, Vitest + Playwright wiring, `backend/docker-compose.local.yml`, the
`.parallels/` gitignore, root `package.json` — plus a grader repair round (ephemeral host ports,
no `container_name`s, `minio-init` dropped because the API's `EnsureBucket` creates the bucket).
Eleven files conflicted. Resolution: **main's version wins for every infrastructure file**
(`CLAUDE.md`, `Makefile`, `.gitignore`, `backend/docker-compose.local.yml`,
`docker-compose.dev.yml`, `desktop/{.gitignore,package.json,playwright.config.ts,
tsconfig.web.json,vitest.config.ts,src/main/index.ts}`), and WAB-44 keeps only what is its own:
- `NotesEngine.tsx`: union — `taskListKeymap` (WAB-122) spread into the shared keymap AND
  `listIndentKeymap()` (WAB-44) registered as its own `Prec.high` extension.
- `.gitignore`: main's + the per-worktree `node_modules` symlink entries (a symlink is not
  matched by the dir-only `node_modules/` rule).
- e2e spec: env var renamed to main's `TWOZERO_USER_DATA_DIR`; the `VITE_API_URL=127.0.0.1:9`
  pin was DROPPED from `test:e2e` because WAB-122's spec does not survive a fully offline app
  (its `+ New` click times out). Instead the spec now (a) starts the same stub API on :8080 when
  the port is free (`desktop/e2e/stubApi.ts`, extracted from WAB-122's spec, which keeps its
  inline copy) and (b) tags its note with a unique token and looks the row up by `LIKE`, so a
  real backend on :8080 pulling foreign notes cannot make the lookup ambiguous.
- `CLAUDE.md`: measured numbers refreshed (2 files / 32 tests, 2 specs), Tab/Shift-Tab and
  Mod-l listed as claimed keys, test-writing notes extended.
- My dev-compose healthcheck bucket bootstrap was discarded (redundant with `EnsureBucket`).

Verified after the rebase: typecheck 0 errors; vitest 32/32 (both files); Playwright 2/2 with
main's unpinned `test:e2e`; go vet clean; both compose stacks via main's `docker:` score command.
