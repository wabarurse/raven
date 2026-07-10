# WAB-6 — twozero: local-testing (Prod/Dev DB isolation)

## Context

Today, "local dev" for twozero2 means running each app against **production** data through an SSH tunnel to `10.0.0.171` (Postgres :15432, MinIO :19000). The memory bank even records the rule *"Never spin up local Postgres or MinIO."* This ticket (WAB-6) **deliberately reverses that rule**: it wants strict isolation so dev work never touches prod data. A single `IS_DEV` flag, triggered from the repo root, should cascade to all three apps and switch every datastore + API URL to a local, throwaway copy.

This plan updates the memory bank's "Local Dev Architecture" section as part of the work, since that recorded rule is being intentionally superseded.

### Decisions confirmed with user (deviations from the literal ticket)
1. **S3/MinIO also goes local.** The Go backend can't boot without S3, so the root compose spins up **Postgres 16 + MinIO** (ticket only mentioned Postgres). Full offline dev, no tunnel.
2. **Orchestration is a root Makefile/shell script, NOT a root `package.json`+`concurrently`.** The Go backend isn't an npm project; adding a Node root to a Go+2-frontend repo was rejected. `cross-env`/`concurrently` from the ticket are dropped in favor of a shell orchestrator that sets `IS_DEV`/`EXPO_PUBLIC_IS_DEV` and launches all three.
3. **Mobile LAN IP comes from `EXPO_PUBLIC_API_URL`** (already the existing var) — no hardcoded IP in source; the dev script sets it to the machine's LAN IP.
4. **Both mobile SQLite files** (`twozero.db` sync engine + `hnotes.db` hnote engine) get the `-dev` suffix — the ticket only named `twozero.db`, but "strict isolation" requires the hnote DB too.

## Steps

1. **Root: local infra compose**
   1. Create `docker-compose.dev.yml` at repo root: Postgres 16 service `twozero_local` (`localhost:5432`, db/user/pass e.g. `twozero`/`twozero`/`twozero`) + MinIO service (`localhost:9000` API, `9001` console) with a one-shot `mc` init container (or documented manual step) creating the `twozero2` bucket.
   2. Volumes for both so dev data persists across restarts; clearly named so they can be wiped.

2. **Root: orchestrator + env**
   1. Add `Makefile` (or `dev.sh`) at repo root with a `dev` target that: (a) `docker compose -f docker-compose.dev.yml up -d`, (b) launches backend with `IS_DEV=true`, (c) desktop with `IS_DEV=true`, (d) mobile with `EXPO_PUBLIC_IS_DEV=true` + `EXPO_PUBLIC_API_URL=http://<LAN_IP>:8080`. Use background jobs + trap-based cleanup, or run each in its own terminal target (`dev-backend`/`dev-desktop`/`dev-mobile`) — a single shell is simplest.
   2. Add a `.env.dev.example` at root documenting `IS_DEV`, the LAN IP, and local DB creds.

3. **Go backend: `IS_DEV` toggle** (`backend/internal/shared/config.go`)
   1. At the top of `LoadConfig`, read `IS_DEV`. When `true`, override the datastore vars with local defaults **before** the `required(...)` checks: `DATABASE_URL=postgres://twozero:twozero@localhost:5432/twozero?sslmode=disable`, `S3_ENDPOINT=http://localhost:9000`, `S3_ACCESS_KEY`/`S3_SECRET_KEY`/`S3_BUCKET` = local MinIO creds. Env vars still win if explicitly set (so overrides remain possible).
   2. Keep `PORT` default `8080` (already local). Prod path (`IS_DEV` unset) is unchanged — still requires `DATABASE_URL` etc.
   3. Update `backend/.env.example` with an `IS_DEV=` line + comment.

4. **Desktop (Electron main): DB file + API URL** (`desktop/src/main/db.ts`)
   1. In `getDb()`, choose the filename by `process.env.IS_DEV === 'true' ? 'twozero-dev.db' : 'twozero.db'` (main process can read `process.env`). Also apply the same dev suffix to the blob cache dir in `desktop/src/main/blobs.ts` for true isolation.
   2. API URL already defaults to `http://localhost:8080` via `VITE_API_URL` (`renderer/.../lib/api/client.ts`, `App.tsx`, `main.tsx`) — confirm `desktop/.env` for dev points at localhost (copy from `.env.example`). No code change needed beyond ensuring the dev `.env`.

5. **Mobile (Expo): DB files + API URL** (`mobile/src/lib/sync.ts`, `shared/hnoteEngine/src/local/db.ts`)
   1. In `mobile/src/lib/sync.ts`, gate `openDatabaseSync(...)` on `process.env.EXPO_PUBLIC_IS_DEV === 'true' ? 'twozero-dev.db' : 'twozero.db'`.
   2. In `shared/hnoteEngine/src/local/db.ts` line 75, same pattern for `hnotes.db` → `hnotes-dev.db`. (Shared lib reads `process.env.EXPO_PUBLIC_IS_DEV`, which Expo inlines at build time — fine for the RN/Metro build; desktop never runs this file.)
   3. API URL: `mobile/src/app/_layout.tsx` and `lib/api/client.ts` already read `EXPO_PUBLIC_API_URL`; the dev orchestrator sets it to `http://<LAN_IP>:8080`. Update `mobile/.env.example` to document `EXPO_PUBLIC_IS_DEV` + the LAN-IP note.

6. **Docs / memory bank**
   1. Rewrite the "Local Dev Architecture" + "Local Dev Session (SSH Tunnel)" sections of `.claude/memory-bank.md` to describe the new `IS_DEV` local-first dev flow (tunnel path kept as an optional "run against prod" note, no longer the default).
   2. Save this plan into `.claude/plans/2026-07-10-wab6-local-testing.md` (per project convention) at implementation start.

## Files touched
- **New:** `docker-compose.dev.yml`, root `Makefile`/`dev.sh`, root `.env.dev.example`
- **Edit:** `backend/internal/shared/config.go`, `backend/.env.example`, `desktop/src/main/db.ts`, `desktop/src/main/blobs.ts`, `mobile/src/lib/sync.ts`, `shared/hnoteEngine/src/local/db.ts`, `mobile/.env.example`, `.claude/memory-bank.md`

## Verification
1. `docker compose -f docker-compose.dev.yml up -d` → `psql postgres://twozero:twozero@localhost:5432/twozero -c '\dt'` (empty), MinIO console at `localhost:9001` shows the `twozero2` bucket.
2. `IS_DEV=true go run ./cmd/api/main.go` from `backend/` → server boots on `:8080`, auto-runs migrations into the **local** Postgres (verify tables now exist), no SSH tunnel running.
3. Create a note via `curl -XPOST localhost:8080/api/notes ...`; confirm the row lands in local Postgres and NOT prod (query prod via tunnel separately to prove isolation).
4. Desktop with `IS_DEV=true`: confirm `twozero-dev.db` (not `twozero.db`) appears under Electron `userData/`; renderer talks to `localhost:8080`.
5. Mobile with `EXPO_PUBLIC_IS_DEV=true`: confirm on-device `twozero-dev.db`/`hnotes-dev.db` created; app reaches backend over LAN IP from a real device.
6. Flip flags off → apps resolve back to prod URLs and prod-named DB files (no dev leakage).

## Post-implementation (per skill workflow)
- Create branch `wabarurse/wab-6-twozero-local-testing`, commit, push, open PR closing WAB-6, and add a **[Branch Log]** comment to the Linear issue.
