---
id: WAB-230
date: 2026-09-16
primitives: [codemirror-decoration-extension, electron-playwright-route-stub]
builds_on: [WAB-217]
gotchas:
  - "The Linear badge widget only renders once the cursor leaves the line (WAB-193 shows link source on the active line). A spec that pastes and then asserts `.cm-linear-link` on the same line sees 0 — press Enter first (cost one red run)."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting: `no such file or directory`). Run the compose loop under `bash -c`."
---

# WAB-230 — remove linear login but not the custom linear tag

Linear: https://linear.app/wabarurse/issue/WAB-230/remove-linear-login-but-not-the-custom-linear-tag
Branch: `feature/WAB-230-a`

## Context
Ticket: "remove the auth in settings but not the url detection within the note". WAB-217 added a Linear card to
Settings (personal API key form + per-account list with Disconnect) and, in the notes editor, detection of pasted
Linear issue URLs (`[WAB-217](url)` → titled link once the backend resolves it) plus the `.cm-linear-link` badge.
The user wants the settings login gone and the note-side detection kept.

## Approach
- **Desktop only, smallest diff.** `SettingsScreen.tsx` loses the whole Linear `<section>` (form, account list,
  error alert) and its state; `useConnectLinear` is deleted from `hooks/useConnections.ts` since nothing calls it.
  `Connection.workspace` stays in the API type because the backend still returns it.
- **Nothing note-side changed.** `shared/notesEngine/src/linearLinks.ts`, `linkExtension.ts`, `notes.css`,
  `lib/linearIssues.ts` and the editor registrations are untouched. Without an account the title lookup answers
  404 and the link stays `[WAB-230](url)`, rendered as the identifier badge — exactly the "unknown issue" path
  WAB-217 already covered.
- **Backend left alone.** The `/api/connections/linear*` routes, `linear.go` and migration 0016 still exist; a
  previously connected account keeps resolving titles, and there is no UI to add or remove one. Removing the
  backend would be a larger, riskier diff (migration down) than the ticket asks for.
- **Tests.** `desktop/e2e/linear-connect.spec.ts` (tested the removed UI) is deleted and replaced by
  `desktop/e2e/linear-settings-removed.spec.ts`: with `/api/connections` stubbed to return a Linear row, Settings
  shows no Linear region / "Connect Linear" button / API-key input / password field / account e-mail / Disconnect,
  Google's Connect is still there; then a new note gets a pasted Linear URL with the lookup stubbed to 404 and the
  `WAB-230` badge with `data-linear-issue` renders. `shared/notesEngine/src/linearLinks.test.ts` (unit) still
  covers the paste transform.

## Outcome

### Shipped
- `desktop/src/renderer/src/features/settings/SettingsScreen.tsx`, `desktop/src/renderer/src/hooks/useConnections.ts`
- `desktop/e2e/linear-settings-removed.spec.ts` (new), `desktop/e2e/linear-connect.spec.ts` (deleted)
- `.claude/memory-bank.md` WAB-230 bullet. No package script changed.

### Verified (2026-09-16, this worktree, after `make link-deps`)
- New spec run against the unchanged build first: red on `region Linear` count 1 vs 0. After the change: green.
  Inverted the badge assertion (`data-linear-issue` = WAB-999): red (`Received: "WAB-230"`), restored.
- `npm run typecheck`: 0 errors. `npm test`: 29 files / 215 tests green.
- `npm run test:e2e`: 34 specs executed, 34 passed, 0 skipped (1.3 min).
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, notes, shared, sync green.
- Looked at the screenshots the spec takes: Settings shows only the Google card with Connect; the note shows
  `wab230-… see [Linear mark] WAB-230` badge with `next` on the line below.
- Docker (`bash -c`, `-p wab230a-*`): `backend/docker-compose.local.yml` build + `up -d --wait` → postgres,
  minio, pgadmin, twozero-api healthy, worker up; `/health` `{"data":{"status":"ok"}}`; API log "migrations
  applied", "api listening". `backend/docker-compose.yml` + local overlay: same. `docker-compose.dev.yml`:
  postgres + minio healthy. All `down -v --remove-orphans`; `docker compose ls -a` shows no wab230a stacks.

### Not proven
- No real Linear API call; the backend Linear code is unchanged and untested beyond its existing Go tests.
- Mobile untouched (no Linear settings existed there).
- Linear writeback: no connection verified for this issue UUID/project was available, so the [Branch Log] comment
  was not posted; this file is the log.
