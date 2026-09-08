---
id: WAB-188
date: 2026-09-07
primitives: [calendar-sync, tasks-sync, data-migration]
builds_on: [WAB-177]
gotchas:
  - "The 'post only, no get' change the ticket says was already made is WAB-181, still Backlog with no branch: main still imports every unlinked Google item each cycle, so a pure DB purge is re-imported one minute after deploy. The import step had to go in the same change."
  - "Soft-deleting a row that still carries google_event_id/google_task_id makes the next worker cycle DELETE it from Google (DeletedAt != nil branch). A purge must clear the link in the same statement or it wipes the user's real calendar."
  - "The only database fingerprint of an import is google_synced_at = created_at (ImportGoogleEvent/ImportGoogleTask stamp both with one NOW()). Any later sync on either side breaks it, so the migration alone cannot find imported rows that were edited/completed after import; the worker finishes the job from Google's side (a linked item with no twozero marker was never created by twozero)."
  - "PATCH writes never re-send the twozero marker (extendedProperties.private.twozero_id / 'TwoZero task: <id>' note), so the marker's presence is stable evidence of who created the item."
---

# WAB-188 — delete the events and todos that were pulled in from Google

Linear: https://linear.app/wabarurse/issue/WAB-188
Branch: `feature/WAB-188-a`

## Context

WAB-177 shipped a bidirectional Google merge: besides pushing TwoZero events/todos to Google it
imported every unlinked Google Calendar event and Google Task into `events`/`todos`. The user
has since decided TwoZero is the source of truth and only pushes (WAB-181 "post only, no get").
The ticket asks to delete the rows that were pulled in.

## Acceptance criteria

1. Events and todos that were imported from Google are deleted from the database and no longer
   appear in the app; events and todos created in TwoZero (and pushed to Google) are untouched.
2. Deleting an imported row must not delete the Google original: the worker must never propagate
   the purge back to Google Calendar / Google Tasks.
3. Purged rows do not come back: the worker no longer imports Google-native items.

## Plan

1. Migration `0012_purge_google_imports`
   1. `UPDATE events/todos SET deleted_at=NOW(), google_*=NULL WHERE deleted_at IS NULL AND
      google_<id> IS NOT NULL AND google_synced_at = created_at` — the exact fingerprint of
      `ImportGoogleEvent`/`ImportGoogleTask` (one INSERT stamps both with the same `NOW()`).
      A pushed row is created by the API and marked synced by a later worker cycle, so its
      two stamps can never be equal.
   2. Soft delete (the app's own delete semantics; links reference ids without FKs) with the
      Google link cleared so the `DeletedAt != nil` sync branch never fires for these rows.
   3. Down migration is a documented no-op: a data purge is not reversible.
2. Worker (`internal/googlesync`)
   1. Remove the two "import unclaimed remote items" loops and the `ImportGoogleEvent` /
      `ImportGoogleTask` repository methods.
   2. A linked local row whose live Google counterpart has no twozero marker was pulled from
      Google: `DiscardImportedEvent`/`DiscardImportedTodo` soft-deletes and unlinks it without
      any Google write. This catches the imported rows the migration cannot see (edited or
      completed after import) using Google as ground truth.
3. Tests first
   1. `service_test.go`: unclaimed remote items are not imported; linked rows without a marker
      are discarded and Google is not written; marked rows still merge as before.
   2. `shared/migrations_test.go`: DB-gated (`TEST_DATABASE_URL`) — migrate to 11, seed an
      imported row, a pushed row and an already-deleted linked row, migrate to 12, assert.
4. Verify: full loop from CLAUDE.md, the DB-gated test against the dev compose Postgres, all
   three compose files standalone, and the local backend stack at migration version 12.
5. Log: this file, memory bank, Linear branch log comment; commit + push (no PR — runner opens it).

## Outcome

### Shipped

- `backend/internal/shared/migrations/0012_purge_google_imports.{up,down}.sql`: soft-deletes and
  unlinks every live event/todo whose `google_synced_at = created_at` (the import fingerprint).
  Rows the user already deleted keep their link so the worker still owns that deletion. The down
  file is a documented no-op (`SELECT 1`) — the purge is not reversible by migration, but rows
  are soft-deleted, so they are recoverable by hand.
- `backend/internal/googlesync/`: the "import unclaimed remote items" loops and the
  `ImportGoogleEvent`/`ImportGoogleTask` repository methods are gone. New rule in both merges: a
  linked local row whose live Google counterpart carries no twozero marker was pulled in from
  Google → `DiscardImportedEvent`/`DiscardImportedTodo` (soft-delete + unlink, `google_synced_at`
  bumped) and **no Google write**, which also covers rows the user deleted in TwoZero before this
  shipped (the old merge would have deleted the Google original). Marked items merge exactly as
  before; the recovery-by-marker path is untouched. Deleted (cancelled) Google stubs are not
  used as evidence because Google omits properties on them.
- Tests: `service_test.go` — `TestServiceAppliesRemoteChangesWithoutImporting` (remote edits to
  TwoZero items still apply, Google-native items are never imported or discarded) and
  `TestServiceDiscardsRowsPulledFromGoogle` (edited-since-import and already-deleted imported
  rows are discarded; zero Calendar/Tasks writes). `internal/shared/migrations_test.go` —
  DB-gated on `TEST_DATABASE_URL`: migrates a throwaway database to 0011, seeds imported /
  pushed / unsynced / pre-deleted rows in both tables, runs `Up`, asserts only the imported rows
  are soft-deleted and unlinked, then steps the down file. Skips without the env var.
- README: one paragraph stating TwoZero is the source of truth and how leftovers are removed.
  Memory bank: new WAB-188 bullet (fingerprint, marker rule, the "clear the link in the same
  statement" trap, how to run the DB-gated test).

### Verified (2026-09-07, this worktree)

- `npm run typecheck`: 0 errors. `npm test`: 7 files / 66 tests green.
- `npm run test:e2e`: electron-vite build + Playwright, 7/7 tests passed, 0 skipped.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, shared green.
  The migration test was also run for real against the dev compose Postgres
  (`TEST_DATABASE_URL=postgres://twozero:twozero@localhost:<port>/twozero?sslmode=disable`): PASS.
- Local backend stack (`-p wab188-local -f backend/docker-compose.local.yml`): built, all five
  services healthy, `/health` ok, `schema_migrations` = 12 clean. **Purge exercised in the
  running container**: seeded an imported-looking and a pushed-looking row in `events` and
  `todos` via psql, rewound `schema_migrations` to 11, restarted `twozero-api` (logs:
  "migrations applied"), then `GET /api/events` / `GET /api/todos` listed only the pushed rows
  and psql showed the imported rows with `deleted_at` set and the Google id NULL while the pushed
  rows kept their ids. Worker logs: healthy idle ("Google sync disabled"). Stack removed with
  `down -v --remove-orphans`.
- Base backend stack (`-p wab188-base -f backend/docker-compose.yml`, standalone, no env): built,
  all services healthy, `/health` ok, version 12, worker idle; removed.
- Dev stack (`-p wab188-dev -f docker-compose.dev.yml`): `build` (nothing to build), `up -d --wait`
  Postgres + MinIO healthy, `pg_isready` accepting connections, `down -v --remove-orphans` clean.

### Not proven

- No live Google account was connected (this checkout must not contain OAuth secrets), so the
  worker-side discard rule is proven only against the package fakes, not against Google's real
  `extendedProperties`/`notes` payloads. The marker parsing itself is unchanged from WAB-177.
- The migration cannot see imported rows that were edited or completed after import (either
  side bumps `google_synced_at`); those are removed by the worker on its first cycle after
  deploy, which needs the Google connection to be present. If the user disconnected Google,
  such rows stay until they reconnect or delete them by hand.
- Nothing here is reachable from the UI (migration + worker), so no e2e spec was added; the
  existing suite was run to prove nothing regressed. The desktop app was not driven by hand.
