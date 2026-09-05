---
id: WAB-179
date: 2026-09-05
primitives: [electron-deep-links, tanstack-conditional-polling]
builds_on: [WAB-178, WAB-177]
gotchas:
  - "`app.requestSingleInstanceLock()` is keyed on the userData path, so e2e runs (each with a temp `TWOZERO_USER_DATA_DIR`) never contend with `make dev` or each other — but it must be requested AFTER `app.setPath('userData', …)`."
  - "Never `setAsDefaultProtocolClient` from a headless (Playwright) launch: on macOS it would re-point the user's real `twozero://` handler at the test bundle. Same rule for `shell.openExternal` — a headless run must not pop the user's browser when a spec clicks Connect."
  - "TanStack v5 `refetchOnWindowFocus` listens to `visibilitychange` only; an already-visible Electron window that merely regains OS focus never fires it, so 'come back from the browser' needs polling or a push (the deep link)."
  - "Vitest + `vi.useFakeTimers()` + TanStack: observer notifications go through `setTimeout(0)`, and the fake clock puts a 0ms timer 1ms AFTER the tick that created it — advance one extra millisecond after each interval or the component never sees the new result."
  - "`vitest.config.ts` has no React plugin: a `.test.tsx` with JSX fails with `React is not defined`; render with `createElement` in a `.test.ts`."
  - "Emitting `app.emit('open-url', {preventDefault(){}}, url)` / `app.emit('second-instance', {}, argv, cwd)` from `app.evaluate` exercises the real main-process deep-link wiring in e2e without an OS handler."
---

# WAB-179 — Google connect: redirect back to the app and show Connected in Settings

Linear: https://linear.app/wabarurse/issue/WAB-179
Branch: `feature/WAB-179-a`

## Context

After the Google consent flow the user was left on the static "Google connected — You can close
this tab" page, and the desktop Settings screen kept showing **Connect** until it was remounted a
minute later: `useConnections` used the default `staleTime`/no polling, and refetch-on-focus never
fired because switching from the browser back to an already-visible Electron window emits no
`visibilitychange`.

## Acceptance criteria (from the ticket)

1. Connect → consent in the system browser → return lands on TwoZero's Settings page showing
   "Connected as <email>" with no manual refresh.
2. If the `twozero://` scheme is not handled (unsigned dev build) the browser page still shows the
   fallback text and Settings still flips to Connected within a few seconds via polling.
3. Polling stops when the row appears and after ~5 minutes (backend `stateTTL`).
4. Vitest for the polling behaviour; e2e spec that stubs `/api/connections` to return the Google row
   after N requests and asserts Settings flips to Connected.

## Plan

1. Tests first: `desktop/src/main/deepLink.test.ts` (pure URL/argv parsing),
   `desktop/src/renderer/src/hooks/useConnections.test.ts` (pure interval function + the hook under
   fake timers: polls every 2s, stops on the row, stops at the TTL, idle without a wait),
   `backend/internal/connections/handler_test.go` (success page redirects, failure page does not),
   `desktop/e2e/google-connect.spec.ts` (polling flip + `open-url`/`second-instance` deep link).
2. Deep link: `protocols` in `electron-builder.yml`; `setAsDefaultProtocolClient` (dev form with
   `process.execPath` + entry script) in `main/index.ts`; single-instance lock + `second-instance`
   argv + `open-url`; `deep-link` IPC push and `deepLink:consumePending` pull; preload bridge
   `window.deepLink`; renderer `useDeepLinks()` → `setActiveView('settings')` + invalidate
   `['connections']`.
3. Backend: success page runs `location.replace('twozero://connected/google')`, text unchanged.
4. Polling: `useConnections(wait?)` with a `refetchInterval` callback
   (`connectionsPollInterval`) — 2s while waiting, `false` once the row exists or after 5 min;
   `refetchIntervalInBackground` so an unfocused window keeps polling. `SettingsScreen` sets the
   wait on Connect, clears it when the row appears or at the TTL, shows a "Waiting…" status line.
5. Verify: typecheck, vitest, e2e, go vet/test; docker not available in this container (see below).

## Outcome

### What shipped

- `desktop/src/main/deepLink.ts` (new, pure): `parseDeepLink`, `findDeepLinkArg`, `isDeepLinkUrl`,
  `DEEP_LINK_SCHEME`.
- `desktop/src/main/index.ts`: claims `twozero://` (skipped under headless), single-instance lock,
  `second-instance` + `open-url` → `handleDeepLink` (focus + `webContents.send('deep-link')`, or
  park it in `pendingDeepLink` until the renderer asks), `deepLink:consumePending` IPC. Headless
  runs also no longer `shell.openExternal` from `window.open` (they log instead).
- `desktop/src/preload/index.ts` + `index.d.ts`: `window.deepLink.{onDeepLink, consumePending}`.
- `desktop/src/renderer/src/lib/deepLink.ts`: `useDeepLinks()`; mounted from `App.tsx`
  (`DeepLinkLayer`).
- `desktop/src/renderer/src/hooks/useConnections.ts`: `CONNECT_POLL_INTERVAL_MS`,
  `CONNECT_POLL_TIMEOUT_MS`, `ConnectionWait`, `hasConnection`, `connectionsPollInterval`,
  `useConnections(wait?)`.
- `desktop/src/renderer/src/features/settings/SettingsScreen.tsx`: wait state, "Waiting for you to
  finish signing in…" status, unchanged Connect/Disconnect/"Connected as" markup.
- `desktop/electron-builder.yml`: `protocols: [{ name: TwoZero, schemes: [twozero] }]`.
- `backend/internal/connections/handler.go`: `googleConnectedDeepLink` + `<script>` on the success
  page; `handler_test.go` (new).
- Tests: `deepLink.test.ts` (6), `useConnections.test.ts` (7), `handler_test.go` (2),
  `e2e/google-connect.spec.ts` (2 tests, fresh app per test, `page.route` stubs `/api/connections`).
- No `package.json` script changed. No `.env` created.

### How it was verified

| Check | Command | Result |
|---|---|---|
| typecheck | `npm run typecheck` | 0 errors |
| unit | `npm test` | 6 files / 61 tests green (13 new: 6 deepLink, 7 useConnections) |
| e2e | `npm run test:e2e` | 5 specs / 7 tests executed and green (google-connect ×2 new); none skipped |
| go | `cd backend && go vet ./... && go test ./...` | vet clean; connections (2 new) + googlesync green |
| docker | — | **not run**: no `docker` binary in this container |

Red-before-green: with `connectionsPollInterval` forced to `false` (rebuilt), the polling spec
failed on `connectionRequests >= 3` (received 1) while the deep-link spec still passed; restored
and rebuilt → both green. (The deep-link spec was not run against a build without `useDeepLinks`.)

Environment notes (this container has no display, no root, no Go, no Docker): Electron ran under a
user-space Xvfb + Debian libs extracted to `/tmp/sysroot`, `--disable-gpu` (no GLX → rAF stalls
otherwise) and a custom `fonts.conf` — without fonts every text box is 0px high, Playwright reports
rendered headings as hidden and CodeMirror typing comes out reversed, which made the pre-existing
specs fail too until fonts were fixed. Go 1.23 toolchain downloaded to `/tmp` (auto-upgraded to
the `go.mod` toolchain).

### What is NOT proven

- The OS-level scheme registration: no macOS/Windows here, and `xdg-open twozero://…` has no
  desktop session in this container. `open twozero://connected/google` on a rebuilt, signed
  macOS app is the manual check the ticket asks for.
- Docker: `docker` is not installed in this container, so the compose stacks were not built or
  run; the Go change is confined to an HTML constant + a unit-tested handler.

### Repair round 1 (grader verdict: typecheck / test / build + docker)

- `npm run typecheck` → `File '@electron-toolkit/tsconfig/tsconfig.node.json' not found`, `npm test` →
  `vitest: command not found`, `npm run build` → `electron-vite: command not found`: the grader
  checks the pushed branch out into a worktree on its own host and nobody runs `make link-deps`
  there, so `desktop/node_modules` does not exist. Fix: `scripts/link-deps.mjs` (the Makefile
  target's logic in Node, `make link-deps` now delegates to it) and root `pretypecheck` /
  `pretest` / `pretest:e2e` / `prebuild` hooks that run it first. The `typecheck`, `test`,
  `test:e2e` and `build` scripts themselves are unchanged. Proven by adding a fresh
  `git worktree` with no node_modules and running `npm run typecheck` there: "linked desktop ->
  …/desktop/node_modules", then tsc ran clean.
- The push also committed the root `node_modules` symlink and an empty root `package-lock.json`
  (`node_modules/` in .gitignore does not match a symlink). Both are untracked again and ignored
  (`node_modules`, `/package-lock.json`).
- docker-build / docker-up: every failure is `failed to connect to the docker API at
  unix:///Users/…/.docker/run/docker.sock` — the grader host's Docker daemon was not running. No
  compose file changed; nothing in the repo can fix that, and this container has no Docker either.
