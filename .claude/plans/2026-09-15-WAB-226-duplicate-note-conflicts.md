---
id: WAB-226
date: 2026-09-15
primitives: [local-first-sync]
builds_on: [obsidian-core-delivery, WAB-216]
gotchas:
  - "kickPush() during a running syncNow() coalesces into that run, so a keystroke typed mid-upload waits for the NEXT trigger (another keystroke, focus, or the 30 s interval) — the stale base rode that later push, never the one in flight."
  - "The client-side conflict copy uses an ISO timestamp with ':' and '.' replaced by '-'; the server's uses Go's '2006-01-02 15-04-05.000'. The reported title had the server format, which pinned the copy to backend/internal/sync/service.go Push, not push.ts."
  - "In a worktree desktop/node_modules is a symlink into the main checkout and vite checks `?raw` imports (pdfjs' worker) against the REAL path, so exportNotePdf.test.ts fails with 'Denied ID' unless vitest's server.fs.allow includes realpathSync(node_modules)."
  - "Under zsh a `$L` compose alias is not word-split; run the compose loop under bash."
---

# WAB-226 — duplicate "(conflict copy …)" notes after editing on the phone

## Context

A note created on the computer came back as `places in nyc to visit (conflict copy
2026-09-15 04-07-36.897)` after the user viewed/edited it on mobile. The timestamp format is the
server's, so `Push` in `backend/internal/sync/service.go` created it: it preserves the displaced
server text whenever an incoming edit is newer than the server row but was *based* on an older
revision (`baseUpdatedAt != notes.updated_at`).

The client sends `base_updated_at`, which `pull` sets to the server's `updated_at` and `push`
advances when the server acknowledges a row — but only through an `UPDATE … WHERE updated_at = ?`
guard that skips rows edited while the upload was in flight (WAB-179-era "mid-push edits stay
dirty"). A phone keystroke landing during an upload therefore kept the *pulled* base. The next
push carried that stale base with newer text, the server treated the device's own previous text
as a foreign concurrent edit, and kept it as a conflict copy. Notes born on the phone were spared
their first time (no base until the first acknowledgement), which is why the report pointed at
"created on the computer".

## Approach

- `shared/notesEngine/src/sync/push.ts`: after the unchanged-row reconcile, when the server's
  canonical row equals what we sent (no displaced text: same content/title, not deleted remotely),
  also `UPDATE notes SET base_updated_at = <canonical updated_at> WHERE id = ? AND updated_at <> ?`.
  The row stays dirty and re-pushes its mid-flight edit on the acknowledged revision. A row whose
  push was *rejected* (server had competing text) keeps its old base on purpose: the retry must
  still make the server preserve that competing text. No backend change; the shared fix covers
  desktop and mobile.
- `desktop/vitest.config.ts`: allow the real `node_modules` path so the unit bar runs in a
  worktree (see gotcha). Not ticket-specific, but `npm test` was red for every worktree candidate.

## Tests

- `shared/notesEngine/src/sync/sync.test.ts` (+2): a pulled note, edited, with a second edit
  during an accepted push → the next push's `baseUpdatedAt` equals the acknowledged `updatedAt`
  (failed before the fix with the pulled clock); and the rejected-push counterpart keeps the old
  base. Both run on real SQLite (`node:sqlite`) with a stubbed `fetch`.
- `desktop/e2e/sync-conflict.spec.ts`: drives the BUILT Electron app against an in-memory model of
  `service.go` (LWW + displaced-text copy). Seeds a computer-created note, opens it, types, holds
  the first push open, types again mid-flight, releases, types once more, and asserts the model
  still holds exactly one title and the local mirror has no `%conflict copy%` row and no dirty
  rows. Against the unfixed build it fails with `places in nyc to visit (conflict copy 2026-09-15
  16-37-18.764)` — the ticket's symptom verbatim.
- `scripts/verify-notes-sync.ts` (`npm run test:sync`): new scenario "an edit typed during an
  accepted upload replays without a conflict copy" against the real Go API + Postgres + MinIO.
  With the fix reverted it fails (`AssertionError`, three copies instead of two); with it, passes.

## Outcome

- `npm run typecheck` 0 errors · `npm test` 28 files / 203 tests green · `npm run test:e2e`
  29 passed (1.2 min), new spec included and seen red first · `go vet ./...` clean, `go test
  ./...` green · `cd mobile && npm run typecheck` clean.
- Containers: `backend/docker-compose.local.yml`, `backend/docker-compose.yml` and
  `docker-compose.dev.yml` each built, came up healthy with `--wait`, answered `/health`
  (`{"data":{"status":"ok"}}`), and were removed with `down -v`. Against the local and prod
  stacks (with a scratch override pinning `API_PUBLIC_BASE_URL` to the published port) the
  two-client verifier passed all 7 scenarios, and the Postgres-backed Go integration tests
  (`internal/sync`, `internal/shared`, `internal/notes`, with `TEST_DATABASE_URL`) passed.
- Ran in the app: the headless built desktop app, Notes screen, opened the seeded note, typed three
  bursts into the editor with the first upload held open, and read `notes`/`sync_state` through
  `window.sync.db`; no page or console errors.
- Not proven: the phone itself (no headless proxy for Expo). The mobile path is the same shared
  `push.ts`, and `useNoteDraft` + `kickPush` produce exactly the mid-flight write pattern the e2e
  and verifier reproduce. Existing conflict copies already on the server are left alone; the user
  can delete them by hand — this ticket stops new ones.
- Linear writeback was not performed: no connection verified for this issue UUID/project was
  available in this run; this file is the branch log.
