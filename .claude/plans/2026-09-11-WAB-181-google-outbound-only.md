---
id: WAB-181
date: 2026-09-11
primitives: [calendar-sync, tasks-sync, worker-poller]
builds_on: [WAB-177, WAB-188]
gotchas:
  - "WAB-188 already stopped new imports, but remote edits/completions and deletions still flowed into linked TwoZero rows. Removing only import loops does not make the sync outbound-only."
  - "Recovering a Google marker and immediately marking the local row synced can swallow an edit made after the original create. Publish current local values before acknowledging the recovered receipt."
---

# WAB-181 — Google Calendar / Tasks outbound-only sync

Branch: `feature/WAB-181-a`

## Context

Authoritative snapshot: issue `279ba720-e547-4d55-997d-c9ace696a86e`, project
`6605b267-97a6-4c8f-9035-375a41cdca98`. The user confirmed that outbound-only means
TwoZero sends its own events, todos, and habit completions to Google, while Google
changes do not alter TwoZero. No ticket or credentials were fetched elsewhere.

## Approach

- `backend/internal/googlesync/service.go` no longer applies Google names, dates,
  recurrence, task completion state, or deletions to TwoZero records. Local create,
  edit, complete, and delete operations continue to publish. An unchanged local
  item survives deletion of its Google copy; a subsequent local edit recreates the
  copy. Removed the obsolete remote-change comparison and unused claimed-ID maps.
- `types.go` and `repository.go` remove the inbound update/delete persistence
  methods, so the publishing service cannot call them accidentally.
- Interrupted-create recovery still uses Google markers, then republishes current
  local values before storing the receipt. This preserves both deduplication and
  local edits made after an interrupted delivery. Habit receipt recovery remains.
- Google list reads remain for delivery markers, deleted-copy detection, and the
  existing WAB-188 protection for legacy imports. This is outbound-only content
  sync, not a ban on HTTP GET. Google-native records are ignored; legacy imported
  rows still get unlinked locally before they could delete a Google original.
- README and memory bank now describe the data direction and these operational
  reads explicitly. No UI, schema, migrations, OAuth scopes, dependencies, compose
  files, or package/scoring scripts changed.

## Tests

Backend behavior is tested with native Go tests, following this repository's Go
verification pattern, rather than wrapping Go in Vitest. Before changing application
code, the new expectations failed for inbound edits, inbound deletes, and mapping
recovery dropping a local edit. They passed after implementation.

`service_test.go` covers remote edits/completions being ignored, Google-native items
not imported, remote deletion with and without a later local edit, and receipt
recovery republishing local values without creating duplicates. Existing local
create/delete, habit delivery/recovery, and safe legacy-import discard tests pass.

`service_integration_test.go` uses a real PostgreSQL repository and a fake Google
API. It snapshots complete stored event/todo rows, runs remote edit/completion and
deletion cycles, and asserts the database is unchanged. It then edits and deletes
locally across repeated cycles, checking each outbound operation happens once and
receipts/tombstones persist correctly. It creates and drops its own test database;
`TEST_DATABASE_URL` only identifies the disposable local compose server.

## Outcome

- `make link-deps`: completed. `npm run typecheck`: zero errors.
- `npm test`: 17 files, 152 tests passed, no unhandled errors.
- `npm run build`: passed; local unsigned macOS app produced.
- `npm run test:e2e`: 18 passed, zero skipped. The built headless Electron app was
  exercised by the existing suite, including Settings Connect polling and Google
  callback navigation, Notes actions, and Graph. No new UI control or behavior was
  introduced; no new Playwright spec or manual desktop session was needed for the
  backend sync change. The Google sync behavior itself was exercised by Go tests,
  not by the UI suite or a live Google account.
- `go vet ./...` and `go test ./...` in `backend`: passed with `TEST_DATABASE_URL`
  pointing at the throwaway `wab181a-dev` PostgreSQL. Both the new sync integration
  test and the existing migration test ran against PostgreSQL (not skipped).
- Built and ran `backend/docker-compose.local.yml` and `backend/docker-compose.yml`
  independently with unique `wab181a-local` / `wab181a-base` project names. Both
  `up -d --wait` and `/health` passed; API/worker logs showed healthy startup. The
  local API also passed create/list/edit/delete smoke checks for events, todos,
  and habits. Both stacks were removed with `down -v --remove-orphans`.
- Combined scoring configuration (`-f backend/docker-compose.yml -f
  backend/docker-compose.local.yml`, project `wab181a-score`): build,
  `up -d --wait`, `/health`, and API/worker log checks passed; containers and
  volumes removed with `down -v --remove-orphans`.
- Dev compose: `build` completed (no buildable services), `up -d --wait` passed,
  PostgreSQL accepted connections, MinIO HTTP readiness passed, logs inspected,
  tests ran, and the stack was removed with its volumes.

`git diff --check` passed. AGENTS.md remains a mode-120000 symlink. No `.env` was
created, scoring scripts were untouched, and generated TypeScript build-info
changes were discarded. Unrelated pre-existing `.codex/` files were left alone.

No live Google account/OAuth, production credentials, Dokploy/Traefik routing, or
mobile runtime was exercised. Google transport tests use local HTTP servers; the
new persistence test uses a fake Google API. The container worker runs in its
normal no-OAuth idle state. Build warnings about missing signing identity and
packaged dependency metadata did not fail the build.

Linear writeback was not performed because no connection was verified for this
exact issue UUID and project. This file is the branch log. The runner owns PR
creation; no PR was opened.
