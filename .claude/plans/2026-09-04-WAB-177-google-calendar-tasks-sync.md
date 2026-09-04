---
id: WAB-177
date: 2026-09-04
primitives: [google-oauth, calendar-sync, tasks-sync, worker-poller]
builds_on: [phase-5a-google-connections, phase-3-events-todos-habits]
---

# WAB-177 — Google Calendar and Tasks sync

Linear: https://linear.app/wabarurse/issue/WAB-177
Branch: `feature/WAB-177-b`

## Context

Google OAuth already requests Calendar and Tasks access and stores encrypted refresh/access tokens,
but the worker is still a signal-waiting Phase 5 stub. Events and todos already have Google ID
columns; habit completions do not yet have a delivery marker.

## Acceptance criteria

1. TwoZero events and the primary Google Calendar synchronize in both directions, including edits
   and deletes, without duplicating linked records.
2. TwoZero todos and the default Google Tasks list synchronize in both directions, including due
   date/completed state, edits, and deletes.
3. Completing a habit creates exactly one already-completed Google Task named after the habit.
4. OAuth access tokens refresh from the encrypted refresh token and refreshed token metadata is
   persisted encrypted.
5. The worker remains healthy when OAuth is not configured or no Google account is connected.
6. Deployment and setup documentation identify the required OAuth client settings and environment
   variables without adding a checkout `.env`.

## Plan

1. Add migration metadata for conflict tracking and habit completion delivery IDs.
2. Add a `googlesync` package: PostgreSQL repository, Calendar/Tasks REST adapter, OAuth token
   client, bidirectional merge service, and periodic runner.
3. Start the runner from `cmd/worker` and pass Google config into the worker container.
4. Add unit tests around mapping, merge behavior, HTTP payloads, and idempotent habit delivery.
5. Document Google Cloud setup and local/deployment variables; update project history.
6. Run the complete verification and container loop, then commit, push, and log the result in Linear.

## Outcome

### Shipped

- `backend/internal/googlesync/`: a worker-owned bidirectional merge service, PostgreSQL repository,
  Calendar v3 / Tasks v1 REST client, encrypted OAuth token refresh, and periodic runner. It uses
  the primary calendar and default task list, follows Google pagination, preserves all-day and
  recurring event semantics, propagates deletes, and imports previously-unlinked Google items.
- Deterministic conflict handling: a local edit made after its last successful Google write wins;
  otherwise a newer Google update is applied. Calendar private properties and task-note markers
  recover interrupted ID writes without duplicates.
- Habit entries become completed Google tasks named after the habit. `habit_entries.google_task_id`
  is the delivery receipt, and the note marker recovers the receipt if Google accepted a create but
  the following DB write failed. Habit receipts never import as normal todos.
- Migration `0011_google_sync` adds external update/success timestamps, habit delivery IDs, and
  uniqueness guards. `cmd/worker` runs immediately and then on `GOOGLE_SYNC_INTERVAL` (default 1m),
  while missing OAuth config/no connected account remains a healthy idle state.
- The worker compose service now receives Google OAuth variables. README and `.env.dev.example`
  document the required OAuth Web client, enabled Calendar + Tasks APIs, exact callback URI, and
  optional poll interval without creating a checkout `.env`.

### Verified

- `npm run typecheck`: 0 errors.
- `npm test`: 2 files / 32 tests green.
- `npm run test:e2e`: built Electron app, 2/2 Playwright specs green.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; new `googlesync` package tests green.
  Also ran its unit tests with the race detector.
- Backend prod+local-override compose: both API/worker images built, all four healthchecked services
  came up, `/health` passed, event/todo/habit-entry CRUD passed, migration columns were queried from
  Postgres, worker logs confirmed a healthy no-credentials idle state, and the stack was removed.
- Root dev compose: Postgres and MinIO came up healthy, `pg_isready` and MinIO live checks passed,
  logs were inspected, and the stack/volumes were removed.

### Not proven

- No live Google account was connected because this checkout must not contain OAuth secrets. The
  exact Calendar/Tasks HTTP contracts, pagination, mapping markers, completed-habit payload, and
  merge behavior are covered with local fake Google endpoints and repository/API fakes.
- Mobile has no Settings connection screen; it still benefits from backend sync after the account
  is connected once from desktop.

## Repair round 1

The grader invoked each backend compose file independently. The local override previously lacked
base service definitions, while the base file assumed Dokploy's external network, secrets, and
fixed MinIO port. The local file now extends every base service so it remains both a standalone
stack and a compatible override. The base file now uses local-safe defaults, project-scoped
networking, healthchecks, and ephemeral host ports; production opts into Dokploy's existing network
with `DOKPLOY_NETWORK_EXTERNAL=true` and supplies real secrets through its environment.

The exact three failed grader commands now pass: standalone local build, standalone local
`up --wait`, and standalone base `up --wait`. The combined base+local backend stack also reached
healthy state and its API `/health` endpoint returned successfully.
