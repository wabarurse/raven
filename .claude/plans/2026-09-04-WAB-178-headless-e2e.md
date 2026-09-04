---
id: WAB-178
date: 2026-09-04
primitives: [electron-main-test-hooks]
builds_on: [WAB-44, WAB-122]
gotchas:
  - "Playwright launches Electron as `electron --inspect=0 --remote-debugging-port=0 -r loader.js <app>`; its loader splices those out of process.argv, but `app.commandLine.hasSwitch('remote-debugging-port')` still sees the Chromium switch, so it is a reliable 'driven by automation' signal in the main process."
  - "A never-shown BrowserWindow still loads, lays out and answers CDP, but rAF stalls unless `webPreferences.backgroundThrottling` is false — Playwright's actionability check waits two animation frames, so clicks would time out."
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
