---
id: WAB-216
date: 2026-09-11
primitives: [local-first-sync, stored-entity-titles, canvas-node-labels]
builds_on: [WAB-120, WAB-176, WAB-200, WAB-201]
gotchas:
  - "Hnotes already had a nullable title in both PostgreSQL and SQLite; repair that column rather than adding a second name field."
  - "Metadata backfills must preserve updated_at or they can beat unsynced offline body edits in LWW. The upgraded notes mirror resets its pull cursor to receive the backfill."
  - "Mobile Babel maps @notes-engine to the package root. Shared title helpers are exported there so Hnote imports do not point at a nonexistent package subpath."
  - "Wiki-link and sidebar fixtures previously assumed the body was the title. Seed or edit title explicitly; an empty CodeMirror document displays a placeholder in its DOM."
---

# WAB-216 — stored note and Hnote titles

Branch: `feature/WAB-216-a`
Linear: https://linear.app/wabarurse/issue/WAB-216/add-titles-column-to-notes-and-hnote-tables

## Context

The supplied snapshot asks for titles on notes and Hnotes, numbered defaults when no name is
provided, and graph labels from titles instead of document content. Scope is issue
`999f668b-7755-4ec9-933b-f54976c99668`, project `6605b267-97a6-4c8f-9035-375a41cdca98`.
No Linear context or environment credentials were fetched.

## Approach

- PostgreSQL migration `0013_note_titles` adds `notes.title` and backfills unnamed notes and
  Hnotes as `new note (x)` / `new hnote (x)`. Existing Hnote names and all document bodies remain
  intact. Both title columns are non-null. Database triggers allocate defaults for omitted,
  null, or whitespace-only titles; separate sequences handle concurrent creates and skip
  existing names. The down migration removes the new notes column and restores Hnote nullability.
- The backfill uses the existing transaction-local sync flag to preserve edit timestamps;
  ordinary REST writes still get their timestamps from the existing database trigger.
- Notes REST DTOs, create/patch allowlists, repositories, and bidirectional sync carry `title`.
  A sync payload from an older client that omits title retains the existing stored title.
  Hnote sync similarly preserves existing titles when an older manifest sends null.
- The shared notes SQLite mirror gets a versioned title migration and resets its delta cursor.
  Shared SQL expressions allocate default names atomically inside create/update statements.
  The Hnote SQLite migration repairs unnamed rows and marks them dirty for its single-writer
  push. Hydration handles unnamed rows from older servers. Existing body, dirty-row protection,
  pinning, deletion, and LWW behavior remain in place.
- Desktop and mobile notes expose a separate title input, saved through the local-first hooks
  on blur/Enter. Note lists, trash, search, link suggestions, graph labels on both platforms,
  and PDF metadata/filenames use the stored title. Creating from the wiki dropdown uses the
  query as the new note's title and leaves its body empty; an empty query uses a numbered default.
  Hnotes retain their existing mobile title editor and desktop view-only behavior.
- Added real SQLite Vitest integration coverage for defaults, concurrent creates, renames,
  migrations, Hnote name preservation, push/pull and dirty-row protection; title assertions for
  legacy wiki links and export. Added PostgreSQL migration and service/sync integration tests.
  Existing E2E fixtures now provide explicit titles while retaining their original behavior checks.

## Outcome

- `make link-deps` completed; no dependencies installed and no `.env` created.
- `npm run typecheck`: zero errors. `npm test`: 19 files / 158 tests, all green.
- `npm run test:e2e`: 19 passed, zero skipped. The new spec failed before implementation at
  the absent title input. Its graph assertion was deliberately inverted, observed failing,
  and restored. The final suite includes the restored spec.
- In the built headless Electron app, opened Notes, created and renamed a note, typed an
  independent body, created additional unnamed notes, cleared a title to restore a numbered
  default, switched notes, reloaded, and opened Graph. Verified SQLite persistence and canvas
  labels for notes and an Hnote. Inspected screenshots of the title above the editor and named
  graph nodes; no unexpected page/console errors. Wiki creation/navigation, PDF export, image
  interactions, and keyboard regressions also passed in the full suite.
- `(cd backend && go vet ./... && go test ./...)`: passed. Also ran `go test ./... -count=1`
  with `TEST_DATABASE_URL` against the isolated local stack; the new migration test and
  CRUD/sync integration test both passed.
- `npm --prefix mobile run typecheck`: passed. `npm run build`: passed, producing the unsigned
  macOS app. The final shared package export adjustment also passed desktop/mobile typechecks
  and all 158 unit tests.
- Built and ran `backend/docker-compose.local.yml`, `backend/docker-compose.yml`, their combined
  scoring configuration, and `docker-compose.dev.yml` as unique `wab216a-*` projects. All four
  `up -d --wait` commands passed. All three backend health endpoints returned OK. Created unnamed,
  blank-named, and explicitly titled notes/Hnotes through each running API, patched pinning,
  renamed them, and verified the returned titles. PostgreSQL accepted connections and every
  MinIO readiness endpoint passed. API/worker logs showed successful startup. All test containers,
  networks, and volumes were removed with `down -v --remove-orphans`.
- No package scripts, compose files, dependencies, or scoring rules changed. `git diff --check`
  passed; AGENTS.md retains mode 120000. Generated TypeScript build info was discarded.

Mobile runtime, Windows/Linux Electron, signed distribution, production credentials, Dokploy/
Traefik routing, and Google OAuth were not exercised. Default numbering is per local store or
server; simultaneous offline creations on different devices can share a title, with UUIDs retaining
identity as they do for any duplicate user-supplied names.

Linear writeback was not performed: no connection was verified for the supplied issue UUID and
project. This repository file is the branch log. PR creation is reserved for the runner.

## Rebase onto main — 2026-09-11

Rebased onto `origin/main` at `c29431b`. Resolved `desktop/e2e/graph-names.spec.ts` by
retaining main's linked-node visibility, unlinking, and entity-retention checks, while giving
each created note an explicit title. The test waits for the newly created note's default title
before renaming it; without that wait it could type into the previous note during creation.

Updated the graph component fixture to use explicit titles with independent bodies. Connected
the note-title E2E fixture to its Hnote before checking their graph labels, preserving main's
rule that isolated entities stay hidden. The title implementation and main's graph filtering
both remain intact. No new production-code changes were needed for the conflict resolution.

Rebase verification: desktop/mobile typechecks and the unsigned desktop build passed; Vitest
passed 20 files / 164 tests; the full Electron suite passed all 19 tests with zero skips;
Go vet/tests passed. Rebuilt and ran all four compose configurations under `wab216a-rebase-*`,
checked backend health and title CRUD, PostgreSQL and MinIO readiness, and reran the Go suite
with `TEST_DATABASE_URL` (including main's new Google-sync integration tests). All passed;
all test stacks and volumes were removed. The same mobile-runtime and production-deployment
limitations above still apply. No scoring scripts or production configuration were changed.

## iOS module-resolution repair — 2026-09-12

The new Hnote title imports failed during iOS bundling: Babel changes `@notes-engine` into
`notes-engine`, but an importer in `shared/hnoteEngine` cannot reach `mobile/node_modules`
through ancestor lookup. Added the three shared package roots (`notes-engine`, `hnote-engine`,
`graph`) to Metro's existing `extraNodeModules` map, retaining native platform selection and
the existing React runtime mappings.

Reproduced the exact reported `Unable to resolve module notes-engine` failure in
`shared/hnoteEngine/src/sync/hydrate.ts` with a clean iOS Expo export before the fix. Clean
production (Hermes bytecode) and development iOS exports both succeeded after it. Expo's
existing Tamagui extraction fallback warnings occurred before and after the change; they do
not prevent bundling. Exports went to `/tmp`; no dependencies were installed or `.env` created.
Physical-device execution and an Xcode native build were not performed.

Verification: desktop/mobile typechecks passed; Vitest passed 20 files / 164 tests; headless
Electron passed all 19 tests with `VITE_API_URL=http://localhost:8080`; Go vet/tests passed.
The initial Electron run inherited an existing remote API setting and failed three assertions
because it pulled live data. Its 11 newly created test notes were identified by their timestamps
and fixtures and soft-deleted through the API. One pre-existing note also had an update during
that run (consistent with the app's automatic legacy wiki-link backfill); without a before
snapshot, no speculative edit was made to that note. Subsequent E2E validation used the local
stub explicitly. No environment files or existing user changes were modified.
