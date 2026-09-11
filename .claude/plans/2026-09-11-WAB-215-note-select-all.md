---
id: WAB-215
date: 2026-09-11
primitives: [codemirror-keymap-extension]
builds_on: [WAB-44, WAB-122]
gotchas:
  - "strata-editor already registers Mod-a through defaultKeymap. The missing path is an open note whose editor is unfocused after selecting it in the sidebar; another editor-only binding does not fix that."
---

# WAB-215 — select all (cmd a)

Linear: https://linear.app/wabarurse/issue/WAB-215/select-all-cmd-a
Branch: `feature/WAB-215-a`

## Context

The supplied authoritative snapshot requires Cmd+A to highlight only the contents of the note,
not the entire app. Scope is issue `34293f98-6f57-4591-8bf4-91e55bbe32b0`, project
`6605b267-97a6-4c8f-9035-375a41cdca98`. No Linear context or environment credentials were fetched.

## Approach

- `shared/notesEngine/src/NotesEngine.tsx` registers CodeMirror's existing `selectAll` command
  as `Mod-a` in a separate `note` scope. strata's default focused-editor shortcut stays intact;
  CodeMirror handles the platform-specific Cmd/Ctrl mapping.
- `desktop/src/renderer/src/components/noteSelectAll.ts` forwards unhandled document key events
  to that scope while a note is mounted, prevents the page default when handled, and focuses
  the note editor. Inputs, textareas, selects, other contenteditable surfaces, dialogs, menus,
  and composition events retain their own behavior. The ViewPlugin removes its listener when
  the editor is destroyed, including note switches and leaving Notes.
- The desktop `NotesEngine.tsx` wrapper includes the plugin in its existing extensions.
- Five Vitest integration tests drive real EditorViews: scoped and repeated selection, empty
  notes, the existing focused shortcut, editable/modal exclusions, other keys and modifiers,
  handled/composition events, and listener cleanup across note changes.
- `desktop/e2e/note-select-all.spec.ts` opens Notes in the built headless Electron app with a
  temporary SQLite directory and stub API, creates two notes, selects one from the sidebar,
  presses Cmd+A repeatedly, and checks both DOM selection endpoints are inside the editor.
  Typing replaces only that note, undo restores it, and the find input selects only its query.
  Saved content is checked through `window.sync.db`.

No schema, dependency, package-script, compose, or mobile changes. The DOM listener lives in
desktop; the shared change only uses existing CodeMirror imports/aliases and keymap registration.

## Outcome

- `make link-deps` completed. `npm run typecheck`: zero errors.
- `npm test`: 16 files / 146 tests passed, no unhandled errors.
- `npm run build`: passed; produced the local unsigned macOS app.
- `npm run test:e2e`: 16 passed, zero skipped. The new test failed before implementation at
  the selection assertion after clicking the sidebar note. After the fix it passed; the
  containment assertion was inverted, observed failing, then restored and passed in the full
  suite. No unexpected page or console errors.
- Inspected the built app screenshot: all three note lines are highlighted, with the app
  navigation, other note, Back button and Export PDF outside the selection.
- `(cd backend && go vet ./... && go test ./...)`: passed.

- Built and ran `backend/docker-compose.local.yml`, `backend/docker-compose.yml`, their combined
  scoring configuration, and `docker-compose.dev.yml` with unique `wab215a-*` project names.
  Every `up -d --wait` passed. All three backend `/health` checks returned
  `{"data":{"status":"ok"}}`; API/worker logs were inspected. PostgreSQL accepted connections,
  MinIO reported ready, and the dev MinIO HTTP readiness endpoint passed. Every stack was removed
  with `down -v --remove-orphans`. These runs use the existing local-only defaults and do not
  exercise Traefik/Dokploy routing or production credentials.
- `git diff --check` passed; AGENTS.md remains mode 120000; no `.env` was created. Generated
  TypeScript build-info changes were discarded. No scoring scripts were modified.

Mobile runtime, Windows/Linux Electron, signed distribution, production secrets/networking and
Google OAuth were not verified. Existing database-gated migration tests were not enabled with
`TEST_DATABASE_URL`; this ticket changes no backend behavior.

Linear writeback was not performed: no connection was verified for the supplied issue UUID and
project. This repository file is the branch log. PR creation is reserved for the runner.
