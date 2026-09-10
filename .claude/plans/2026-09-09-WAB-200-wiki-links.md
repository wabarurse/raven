---
id: WAB-200
date: 2026-09-09
primitives: [codemirror-decoration-extension, strata-live-mode-reveal]
builds_on: [WAB-193, WAB-120]
gotchas:
  - "strata-editor already renders wiki links as replacement widgets. Reuse its exported wikilinkExtension with a click callback; a second decoration layer is hidden by its widgets. Unit fixtures need strata's modeField."
  - "CodeMirror completion detail text contributes to the accessible option name; note-only suggestions need only their note label."
  - "The initial workspace-write sandbox blocked Git's index outside the worktree, external DNS, Electron, Docker, and test-server ports. All repository verification was rerun after the user enabled Full access."
---

# WAB-200 — links should be created via [[]]

Linear: https://linear.app/wabarurse/issue/WAB-200/links-should-be-created-via
Branch: `feature/WAB-200-a`

## Context

The ticket requires other-note suggestions after typing `[[`, inline clickable links that navigate
to the destination page, removal of links from the top tab, and a page stack with a Back button.
The full description was retrieved from Linear after network access was enabled.

## Approach

- `desktop/src/renderer/src/components/wikiLinkExtension.ts` provides CodeMirror completion for
  `[[query`. Matching is case-insensitive; mouse or keyboard accepts a suggestion and Escape cancels.
  Completion consumes auto-paired closers and inserts `[[note:id|label]]`, preserving stable identity
  across renames and duplicate titles. Code and escaped prefixes do not trigger completion.
- Reuse strata-editor's wiki-link rendering and click handler. Labels render inline after leaving
  the active line; clicking opens the target note. Source remains editable on the active line.
- The desktop `NotesEngine.tsx` wrapper offers other local notes, ranked by the existing graph degree
  metric, and creates the graph relationship through `useCreateLink`. Existing and pending pairs
  are not posted again. API errors use the existing mutation toast. The shared editor only gains an
  optional extension prop; note saves still use the shared local-first hook and SQLite.
- `NoteScreen.tsx` removes the header link list and Link button, retaining PDF export. Inline
  navigation pushes the current note ID; Back pops it. Deleted notes are skipped, selecting another
  note from the list starts a fresh stack, and Back is disabled when the stack is empty.
- Five new Vitest tests cover completion, case-insensitive matching, literal exclusions, bracket
  pairing, cancellation, keyboard acceptance, rendered links, source reveal, and navigation.
- `desktop/e2e/wiki-link.spec.ts` drives the built Electron app with isolated SQLite and a stub API:
  creates notes, selects a completion, checks the graph-link request and saved Markdown, follows
  A → B → A, and clicks Back twice to prove LIFO navigation and preservation of edits.

No schema, backend, dependency, compose, or package-script changes. All new DOM behavior is desktop-only.

## Outcome

- `make link-deps` completed; `npm run typecheck` passed with zero errors.
- `npm test`: 13 files / 127 tests passed.
- `npm run build`: passed (unsigned local macOS package).
- `npm run test:e2e`: 12 passed, zero skipped. The new test failed before header removal, then passed
  after implementation. Its rendered-link assertion was also inverted, observed failing, and restored.
- Opened Notes in the built headless Electron app, clicked + New, typed `[[`, selected another note,
  clicked the rendered link, and used Back through two navigation levels. No unexpected page or console
  errors. Inspected the captured screenshot: a purple inline link, Back at the left of the header,
  PDF export at the right, and no header link list.
- `(cd backend && go vet ./... && go test ./...)`: passed.
- Built and ran all three compose files independently with unique `wab200a-*` project names.
  Both backend stacks returned `{"data":{"status":"ok"}}` from `/health`; the local pgadmin,
  postgres, minio, and API healthchecks passed. Dev postgres/minio were healthy. Every stack was
  torn down with `down -v --remove-orphans`.
- `git diff --check` passed; AGENTS.md remains mode 120000; no .env was created.

Mobile behavior, signed distribution, and offline graph-link creation were not verified. Navigation
history is session-only; graph relationships still use the existing online API. Local note content
continues to save independently of that API.

The runner-supplied `tests/acceptance/WAB-200.spec.ts` was also executed with
`desktop/node_modules/.bin/playwright test --config tests/acceptance`. It passed its link-creation
and reload steps, then failed at line 316 expecting the source-note link button in the target's
header. That assertion conflicts with the ticket's explicit instruction to remove header links.
The header stays removed; the supplied acceptance test was not edited or committed. This separate
acceptance check is reported as failing, despite all repository checks passing.

## Follow-up — create a note from the dropdown

The user requested a new-note action alongside existing-note suggestions. The dropdown now offers
`Create new note` for an empty query, or `Create new note: <typed text>`. Selecting it creates a local
note with that text as its content (default `Untitled note`), inserts the durable reference, and
creates the existing graph relationship. The user stays on the source page and can follow the link.

`wikiLinkExtension.ts` shares one insertion helper between existing and newly created notes. Its
optional async create callback is supplied by the desktop wrapper through `useCreateNote`; notes
are never created through a direct HTTP request. While creation is pending, duplicate submissions
are ignored. Failures leave the source unchanged and can be retried, with the existing mutation
toast reporting errors. If the source editor is closed, edited, or its cursor moved before creation
finishes, no late insertion occurs; the created note remains available in the notes list.

Added three integration tests for empty/named creation, failure/retry, duplicate submission, and
editing/closing the source during creation. The new Electron e2e selects the create option, checks
both notes in SQLite and the graph-link request, follows the link, and uses Back. It was observed
failing before implementation; its navigation assertion was then inverted, observed failing, and
restored to green. Inspected a screenshot showing the named create action in the actual dropdown.

Verification: typecheck, 130 unit tests, desktop build, 13 Electron e2e tests (zero skips), Go vet/tests,
and all three independently built/running Docker stacks passed. Both backend health endpoints
returned OK; all test containers and volumes were removed. The previously documented header-link
acceptance mismatch remains; that separate supplied spec was not rerun for this follow-up.
