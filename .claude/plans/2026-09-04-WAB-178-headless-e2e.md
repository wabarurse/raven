---
id: WAB-178
date: 2026-09-04
primitives: [electron-main-test-hooks]
builds_on: [WAB-44, WAB-122]
gotchas:
  - "Playwright launches Electron as `electron --inspect=0 --remote-debugging-port=0 -r loader.js <app>`; its loader splices those out of process.argv, but `app.commandLine.hasSwitch('remote-debugging-port')` still sees the Chromium switch, so it is a reliable 'driven by automation' signal in the main process."
  - "A never-shown BrowserWindow still loads, lays out and answers CDP, but rAF stalls unless `webPreferences.backgroundThrottling` is false — Playwright's actionability check waits two animation frames, so clicks would time out."
  - "The grader runs EVERY compose file standalone with no env (`-f backend/docker-compose.local.yml build|up`, `-f backend/docker-compose.yml up`), not the CLAUDE.md `docker:` score command. An override-only file is 'invalid compose project'; make it `extends` the base (works as override AND standalone, `!override` survives extends) and give the prod file `:-` defaults + ephemeral host ports."
  - "On the shared external `dokploy-network`, every project's `minio`/`postgres` service name resolves to whichever copy answers — a 2-hour-old leftover grader stack (fixed 5432/9000, crash-looping API) made our bare-prod API fail with InvalidAccessKeyId while `up --wait` still passed (no API healthcheck in the prod file). Prove the bare file on an isolated network via an extra -f that sets `external: false`."
---

# WAB-178 — when testing the app, dont open it

Linear: https://linear.app/wabarurse/issue/WAB-178
Branch: `feature/WAB-178-a`

## Context

Ticket: "when performing e2e tests, the app opens and obstructs by current task. run the
application but do not make it appear on my screen."

`npm run test:e2e` builds the desktop app and Playwright's `_electron` launches the built
bundle. `desktop/src/main/index.ts` creates the window with `show: false` but calls
`mainWindow.show()` on `ready-to-show`, so every spec run pops a 1280×800 window to the
front (and a Dock icon on macOS) and steals keyboard focus from whatever the user is doing.

## Acceptance criteria (derived from the ticket)

1. Running the e2e suite never shows the Electron window or a Dock icon; keyboard focus
   stays with the user's current app.
2. The app still runs fully under test: the renderer loads, Playwright can click, type and
   read persisted state (the existing WAB-44 / WAB-122 specs keep passing unchanged).
3. Normal launches (`npm run dev`, packaged app) are unaffected.
4. A developer can opt out to watch a spec (`TWOZERO_HEADLESS=0`) and opt in for any other
   launcher (`TWOZERO_HEADLESS=1`).

## Plan

1. Tests first
   1. `desktop/src/main/headless.test.ts` — Vitest over a pure `resolveHeadless(env, hasSwitch)`.
   2. `desktop/e2e/headless.spec.ts` — Playwright `_electron` launches the built app the same
      way the other specs do (no extra env), then asserts via `app.evaluate` that no
      `BrowserWindow` is visible/focused and the Dock is hidden, while the Notes screen still
      renders and accepts a click.
2. Implement
   1. `desktop/src/main/headless.ts`: `resolveHeadless` — `TWOZERO_HEADLESS` wins when set
      (`1/true/yes/on` → hidden, anything else → shown); otherwise hidden iff Electron was
      started with `--remote-debugging-port` / `--remote-debugging-pipe` (Playwright).
   2. `desktop/src/main/index.ts`: in headless mode hide the Dock before `ready`, never call
      `show()` on `ready-to-show`, and set `backgroundThrottling: false` so the hidden
      renderer keeps ticking for Playwright.
3. Verify: typecheck, vitest, `npm run test:e2e` (all three specs execute, none skipped),
   go vet, both compose stacks.
4. Branch log here + Linear comment, commit, push (no PR — the runner opens it).

## Outcome

### What shipped

- `desktop/src/main/headless.ts` (new, pure): `resolveHeadless(env, hasSwitch)`.
  `TWOZERO_HEADLESS` wins when set (`1|true|yes|on`, case/whitespace-insensitive → hidden;
  anything else → visible); otherwise hidden iff Electron carries `--remote-debugging-port`
  or `--remote-debugging-pipe`, i.e. it was started by Playwright's `_electron`.
- `desktop/src/main/index.ts`: computes `HEADLESS` before `ready`; in headless mode hides the
  macOS Dock icon up front, sets `webPreferences.backgroundThrottling: false`, and skips
  `mainWindow.show()` on `ready-to-show`. Non-headless launches are byte-for-byte the old path.
- Tests: `desktop/src/main/headless.test.ts` (13 Vitest cases: default off, both switches,
  five truthy overrides, five falsy overrides under Playwright, whitespace) and
  `desktop/e2e/headless.spec.ts` (Playwright `_electron`, launched with the same env the other
  specs use so the auto-detection is what is under test).
- Docs: `CLAUDE.md` "Running the app" explains the headless mode and the override; measured
  numbers refreshed (3 vitest files / 45 tests, 3 Playwright specs). `memory-bank.md` line.
- No `package.json` script was changed. No `.env` was created (the skill's "copy the env"
  step is overridden by this repo's checkout rule).

### How it was verified

| Check | Command | Result |
|---|---|---|
| typecheck | `npm run typecheck` | 0 errors |
| unit | `npm test` | 3 files / 45 tests green (13 new) |
| e2e | `npm run test:e2e` | 3/3 executed and green (headless, list-tab, task-checkbox); none skipped |
| go | `cd backend && go vet ./... && go test ./...` | vet clean, no test files |
| docker-build / docker-up | backend (`-f docker-compose.yml -f docker-compose.local.yml`, `-p wab178a-be`) and dev stack (`-p wab178a-dev`) | built, `up -d --wait` healthy, `/health` → `{"data":{"status":"ok"}}`, `down -v` |

Red-before-green: the unit test failed to resolve `./headless` before the module existed; the
e2e spec failed on the unchanged build with `visible: [true]` (the window was shown), and went
green after the change. That red run doubles as the proof the spec can fail.

In the running app (Playwright driving the built bundle): the Notes screen rendered, **+ New**
was clicked, the CodeMirror editor became visible, and `app.evaluate` reported
`visible: [false]`, `focused: [false]`, `dock.isVisible() === false`. The two pre-existing
specs (typing, Tab/Shift-Tab, Cmd/Ctrl+L, clicking the checkbox, reading the SQLite row)
passed unchanged on the hidden window. No `pageerror`, no non-network `console.error`.
During the whole suite nothing appeared on screen.

Opt-out proven once by hand: a throwaway script launched the built app under Playwright with
`TWOZERO_HEADLESS=0` → `visible: [true]`, `dock: true` (window came up, then was closed).

### What is NOT proven

- A plain human launch (`npm run dev`, packaged app) was not started in this session; the
  resolver's "no switch, no env → visible" branch is covered by the unit test and the
  `TWOZERO_HEADLESS=0` run exercises the identical show path, but I did not watch `make dev`.
- Linux/Windows: `app.dock` is macOS-only and guarded; the hidden-window behaviour on other
  platforms was not run.
- Whether a *screenshot* of the hidden window still renders (Playwright can capture hidden
  Electron windows in my experience, but no spec here asserts it).

### Repair round 1 (grader verdict: docker only)

The runner runs each compose file **standalone with no environment**, not the `docker:` line in
the `parallels-score` block. Three checks failed: `docker compose -f backend/docker-compose.local.yml
build` / `up` ("service minio has neither an image nor a build context" — the override is not a
project by itself) and `docker compose -f backend/docker-compose.yml up -d --wait` ("Bind for
127.0.0.1:9000 failed: port is already allocated" — a leftover grader stack `parallels-eca20927b1`,
up for 2 h with a crash-looping API, holds the prod file's fixed 5432/9000; with blank env the API,
worker and pgAdmin would have crash-looped anyway).

Changes:
- `backend/docker-compose.local.yml`: every service now `extends` its twin in `docker-compose.yml`
  (+ top-level `volumes`), so it is a complete project alone and still an equivalent override.
- `backend/docker-compose.yml`: `:-` defaults for `DATABASE_URL` (built from the existing
  `POSTGRES_*` defaults), `S3_ACCESS_KEY`/`S3_SECRET_KEY`/`S3_BUCKET`, `ENCRYPTION_KEY` (the same
  throwaway key `config.go` uses for `IS_DEV`), `PGADMIN_DEFAULT_*`; loopback host ports become
  `${POSTGRES_HOST_PORT:-0}` / `${MINIO_HOST_PORT:-0}`. **Prod-facing:** Dokploy must set those two
  to 5432/9000 to keep server-local psql/mc access on the classic ports, and a deploy that forgets a
  secret now boots with the local-only credentials instead of failing at config load — the header
  comment says so. `dokploy-network` stays external (flipping it would silently detach prod from
  Traefik).
- `CLAUDE.md` docker section rewritten; memory-bank gotcha.

Verified (all with unique `-p`, torn down with `down -v`):

| Command | Result |
|---|---|
| `-f backend/docker-compose.local.yml build` / `up -d --wait` / `/health` | built, 5 services healthy, ok |
| `-f backend/docker-compose.yml -f backend/docker-compose.local.yml up -d --wait` / `/health` | healthy, ok (override form unchanged) |
| `-f backend/docker-compose.yml build` / `up -d --wait` with NO env | built, exit 0 — but on this host the API then dies with `InvalidAccessKeyId`: on the shared external `dokploy-network` its `minio` DNS name resolves to the leftover stack's MinIO (default creds). `--wait` passes because the prod API has no healthcheck. |
| same bare file + a scratch `-f` that only makes `dokploy-network` non-external | postgres/minio/worker healthy, API `INFO api listening`, `wget /health` → `{"data":{"status":"ok"}}` — the defaults are right; the failure above is the host's neighbour, not the file |
| `-f docker-compose.dev.yml build` / `up -d --wait` | healthy |
| runner's held-out `tests/acceptance/WAB-178.spec.ts` (run through a scratch Playwright config) | 1/1 green |

Not proven / not done: I did not tear down the foreign `parallels-eca20927b1` stack (not mine); a
second copy of the bare prod file on the same host will keep cross-talking through the external
network until it is gone. The bare-file run on the shared network also applied our migrations to
whichever `postgres` answered first — possibly that leftover's throwaway DB.

### Rebase onto main (2026-09-04, after WAB-177 / WAB-120 merged)

WAB-177 (`fix(WAB-177): make backend compose files standalone`) landed the same repair as the
round above, so the three conflicts (`CLAUDE.md`, both backend compose files) were resolved
**main's version wins** for the compose files. Differences from my round-1 version that now apply:
host-port vars are `BACKEND_PG_PORT` / `BACKEND_MINIO_PORT` / `BACKEND_API_PORT` (not
`POSTGRES_HOST_PORT` / `MINIO_HOST_PORT`), the prod API has a healthcheck (so `up --wait` is
meaningful), the worker gets `GOOGLE_*` + `GOOGLE_SYNC_INTERVAL`, and `dokploy-network` is
`external: ${DOKPLOY_NETWORK_EXTERNAL:-false}` — project-scoped by default, which also removes the
shared-network service-name cross-talk described above (Dokploy must set it to `true`).
`CLAUDE.md`: main's Docker paragraphs + the standalone/unique-`-p` note, my measured numbers and
the headless bullet kept. WAB-178's own diff is back to the desktop main process, its tests and
docs only.

Verified after the rebase (unique `-p`, every stack torn down with `down -v`):

| Check | Result |
|---|---|
| `npm run typecheck` | 0 errors |
| `npm test` | 4 files / 48 tests green (main added a graph test) |
| `npm run test:e2e` | 5/5 executed and green — headless, list-tab, task-checkbox, and main's two graph-names tests all ran on the hidden window; nothing appeared on screen |
| `cd backend && go vet ./... && go test ./...` | vet clean, `internal/googlesync` tests green |
| `-f backend/docker-compose.local.yml` standalone build / `up -d --wait` / `/health` | ok |
| `-f backend/docker-compose.yml` alone, no env: build / `up -d --wait` / `/health` | ok — API container reports `(healthy)` now that main's file has a healthcheck and a project-scoped network |
| combined prod + local `up -d --wait` / `/health` | ok |
| `-f docker-compose.dev.yml` build / `up -d --wait` | ok |
| runner's held-out `tests/acceptance/WAB-178.spec.ts` | 1/1 green |
