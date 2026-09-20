# twozero2 — agent brief

Self-hosted personal platform: Go API (`backend/`), Electron/React desktop (`desktop/`),
its Svelte + Tauri rewrite (`desktop/v2/`, WAB-238 — see "Desktop v2" below), the Svelte +
Capacitor iOS app (`mobile/v2/`, WAB-243 — see "Mobile" below), the Svelte UI both of those render
(`shared/ui/`), and framework-agnostic engines shared by every app (`shared/`).
Architecture and every past decision live in `.claude/memory-bank.md`; per-ticket history in
`.claude/plans/` (one file per ticket, YAML frontmatter, read the newest first). Don't paste either here.

## Checkout rules
- **There is no `.env` in this checkout and you must not create one.** Local dev needs no secrets:
  `IS_DEV=true` switches the backend/desktop to the throwaway `docker-compose.dev.yml` stack, and
  `backend/docker-compose.local.yml` carries local-only credentials for the prod compose file.
- A git worktree has no `node_modules`. `make link-deps` / `npm run link:deps` (both run
  `scripts/link-deps.mjs`) symlink the main checkout's `desktop/`, `desktop/v2/`, `mobile/v2/`
  node_modules, plus a root `node_modules` → `desktop/`'s so specs under `tests/` resolve
  `@playwright/test`; dirs that already have their own are skipped. The root `typecheck`, `test`,
  `test:e2e` and `build` scripts run it themselves via npm `pre*` hooks (WAB-179 repair: the
  grader checks out a worktree that no human ever linked). Do not `npm install` per worktree.
- `AGENTS.md` is a symlink to this file — `make link-agents` (or `npm run link:agents`) repairs it;
  `git ls-files -s AGENTS.md` must show mode `120000`.
- Never commit `.parallels/` (runner state; root `.gitignore` covers it).

## Verification loop (run in this order, all from the repo root)
```bash
make link-deps                                  # once per worktree; idempotent (the npm scripts below also run it)
npm run typecheck                               # desktop: tsc node + web projects. Bar: 0 errors.
npm test                                        # vitest (jsdom) over desktop/ + shared/. Bar: all green, 0 unhandled errors.
npm run test:e2e                                # electron-vite build, then Playwright drives the BUILT Electron app. Bar: all green — a skip is NOT a pass.
(cd backend && go vet ./... && go test ./...)   # Bar: vet clean. (connections, notes, shared and sync have tests; every other package prints "no test files".)
```
Measured on `feature/WAB-179-a` (2026-09-05): typecheck 0 errors · vitest 6 files / 61 tests ·
Playwright 5 specs / 7 tests · go vet clean, 2 Go test packages green.
- `desktop`'s `npm run lint` is **broken on main** (eslint is not a dependency: `eslint: command not
  found`). It is not part of the bar; don't "fix" it inside an unrelated ticket.
- Deployable containers are only proven by running them. Every compose file is a complete project
  on its own (the local file `extends` the prod one) and all of them publish EPHEMERAL host ports by
  default (`BACKEND_*_PORT` / `DEV_*_PORT`, default 0), so they can run side by side with `make dev`,
  other checkouts and graders — always pass a unique `-p`. Read a port with
  `docker compose … port <service> <container-port>`.
```bash
L="docker compose -p <unique> -f backend/docker-compose.local.yml"   # standalone (extends the prod file); adding -f backend/docker-compose.yml first is equivalent
$L build && $L up -d --wait                     # --wait: postgres, minio, pgadmin, twozero-api all healthy
curl -fsS "http://$($L port twozero-api 8080)/health"   # {"data":{"status":"ok"}}
$L down -v --remove-orphans
D="docker compose -p <unique> -f docker-compose.dev.yml"
$D build && $D up -d --wait && $D down -v --remove-orphans
```
  The backend files are independently runnable with local-only defaults. Dokploy sets
  `DOKPLOY_NETWORK_EXTERNAL=true` plus real secrets to join its external network. `make dev-infra`
  pins the dev stack to 5432/9000/9001 (what `IS_DEV` expects).

## Running the app
- The GUI (`make dev`, `make dev-desktop`, `cd desktop && npm run dev`) is for humans watching.
- The headless proxy for agents is `npm run test:e2e`: it builds `desktop/out/` and launches it via
  Playwright's `_electron` with `TWOZERO_USER_DATA_DIR` pointed at a temp dir (isolated SQLite +
  blob cache, never real data). Add a spec under `desktop/e2e/` for anything a user clicks.
- E2E runs are headless (WAB-178): the main process detects Playwright's `--remote-debugging-port`
  switch (`desktop/src/main/headless.ts`) and never shows the window or a Dock icon, so a test run
  must not steal the user's screen or focus. `TWOZERO_HEADLESS=0` shows it (watch a spec);
  `TWOZERO_HEADLESS=1` hides it for any other launcher. Playwright clicks/types work hidden because
  `backgroundThrottling` is off in that mode — don't reintroduce a `show()` on `ready-to-show`.
- Mobile's headless proxy is `cd mobile && npm run test:e2e` (Playwright WebKit at a phone
  viewport over `mobile/v2/e2e/harness.ts`); `npm run test:ios` builds the real iOS app for the
  simulator and runs its native self-test there (see "Mobile" below).

## Invariants (break these and review/build fails)
- Shared engines (`shared/{notesEngine,graph,hnoteEngine}/src`) stay platform-agnostic: no
  platform module imports — every native capability comes in through an injected adapter
  (`configureSync`, the `Bridge` in `shared/ui/src/lib/platform.ts`). `shared/ui` is Svelte and
  DOM-only by design; it reaches Tauri/Capacitor only through that `Bridge`.
- Every external import from `shared/` must resolve through the alias maps in
  `desktop/electron.vite.config.ts`, `desktop/tsconfig.web.json` **and** `desktop/vitest.config.ts`
  (same list, three places) — add a package to all three or shared code breaks in one of them.
- Notes are local-first: never call the HTTP API for notes from UI code; go through the shared
  hooks (`useNotes`/`useUpdateNote`) which write SQLite and let the sync scheduler push.
- Backend: `updated_at` is set by DB trigger only; every list query filters `deleted_at IS NULL`;
  migrations are `.up.sql`/`.down.sql` pairs under `backend/internal/shared/migrations/` and run
  from `twozero-api` only.
- Editor keyboard shortcuts are CodeMirror `keymap` bindings registered in
  `shared/notesEngine/src/NotesEngine.tsx` (user extensions are appended after strata-editor's
  defaults; the React-free keymaps/extensions themselves live in `editorExtensions.ts`). Check
  `@codemirror/commands` `defaultKeymap` before claiming a key. Already claimed: `Mod-l`
  (task checkbox, `taskListShortcut.ts`), `Tab`/`Shift-Tab` (list nesting, `listIndentExtension.ts`,
  `Prec.high`).

## Desktop v2 (Svelte + Tauri, `desktop/v2/`)
- Same features and look as `desktop/` (it imports v1's `global.css`/`workspace.css`/`notes.css`
  and uses v1's class names; Tailwind v4 scans `desktop/v2/src` and `shared/ui/src`). Rust (`src-tauri/src`) replaces the Electron
  main process: `db.rs` (rusqlite), `blobs.rs` (+ `twozero-blob://`), `pdf.rs`, `deep_link.rs`,
  `headless.rs`. `src/lib/tauriBridge.ts` (the shared `Bridge`) is the only door to it; the
  screens themselves live in `shared/ui` (see below).
- Reuse, don't fork: shared engines come from `shared/`, and plain-TS editor/attachment modules
  from v1 via the `@v1/*` alias. Keep `desktop/v2/vite.config.ts` aliases and `tsconfig.json`
  paths in sync; the bare `@notes-engine` resolves to `shared/ui/src/lib/notesEngine.ts` (no React).
  Shared code imported by v2 must not import React (`sync/statusStore.ts`, `editorExtensions.ts`
  exist for that). Dependency versions shared with v1 are pinned exactly in its package.json.
- Checks (from `desktop/v2`): `npm run typecheck` (svelte-check, 0/0) · `npm test` (vitest) ·
  `npm run test:rust` (cargo) · `npm run test:e2e` (builds the debug app, then Playwright WebKit
  over `e2e/harness.ts`, plus `--self-test` / `--print-pdf` on the real binary). A worktree needs
  `npm install` in `desktop/v2` until the main checkout has its own `desktop/v2/node_modules`
  for `make link-deps` to link. Root shortcuts: `npm run check:v2`, `npm run test:e2e:v2`.
- The root `desktop/vitest.config.ts` excludes `desktop/v2/**` (it has its own config).

## Shared UI (`shared/ui/`)
- The Svelte components, screens and data layer desktop v2 and mobile both render (moved out of
  `desktop/v2/src` in WAB-243; alias `@ui`). Each app supplies a `Bridge` (`desktop/v2/src/lib/
  tauriBridge.ts`, `mobile/v2/src/lib/capacitorBridge.ts`) and its own shell. Mobile-only hooks:
  `app.navigator` (screen-stack navigation), `configureHnoteSource` (local handwritten notes),
  `NotesList layout="full"`, `NoteEditor folding={false}`.
- `shared/ui/vite.ts` is the one alias list (`uiAliases(appRoot)`, `PINNED_PACKAGES`, `DEDUPE`)
  both apps' `vite.config.ts`/`vitest.config.ts` use; each app's `tsconfig.json` `paths` must match
  it. A new package imported by `shared/ui` goes in `PINNED_PACKAGES`, both apps' package.json
  (same pinned version) and both tsconfigs. Its unit tests run in desktop/v2's vitest.

## Mobile (Svelte + Capacitor, `mobile/v2/`)
- Core features only (simplified after the 2026-09-19 iPhone review): two tabs (Notes =
  shared explorer, Handwritten), a note screen (back, reading toggle, 6-button formatting bar,
  one 5-item actions sheet), the attachment screen, PencilKit notebooks with the page manager,
  and automatic sync for both. No graph, spotlight, tabs/history, outline or source mode on the
  phone — keep it that way unless asked. Row actions open by long-press (`src/lib/longPress.ts`).
  Built from `shared/ui`. `src/screens` are the
  phone layouts, `src/hnotes` the local-first handwritten store (async repo/hydrate/push over
  `hnotes.db`), `src/lib/native.ts` the two app-local plugins in `ios/App/App/Native/`:
  `TwozeroNative` (SQLite, Documents/ blobs, PDF → share sheet, clipboard, links) and `HnoteCanvas`
  (the PencilKit view from `ios/App/App/Hnote/`, overlaid on the webview at a measured rect —
  hide it while a web sheet covers it). Register new native plugins in `MainViewController.swift`.
- Keeps the Expo app's bundle id and on-device paths (`Documents/SQLite/*.db`, `Documents/files|
  hnotes/…`) so updates keep unsynced data — don't move them. App icon: `desktop/build/icon.icon`,
  referenced by the Xcode project. `VITE_API_URL` (default prod) and `VITE_IS_DEV` are baked in at build.
- Checks (from `mobile/v2`): `npm run typecheck` (svelte-check 0/0) · `npm test` (vitest, node:sqlite)
  · `npm run test:e2e` (build + Playwright WebKit, 390×844, native plugins stood in by the harness)
  · `npm run test:ios` (build, `cap sync`, simulator build, then the app's `--twozero-self-test`:
  SQLite, blobs, PDF, PencilKit). Root shortcuts: `npm run check:mobile`, `npm run test:e2e:mobile`,
  `npm run test:ios`. A worktree needs `npm install` in `mobile/v2` until the main checkout's
  `mobile/v2/node_modules` is the Capacitor one. The root vitest excludes `mobile/v2/**` and `shared/ui/**`.

## How to write a test here
- **Unit / integration**: `*.test.ts(x)` next to the code, anywhere under `desktop/`, `shared/` or the
  repo root — `desktop/vitest.config.ts` scans the whole repo (jsdom, `vitest.setup.ts` stubs the
  layout APIs CodeMirror needs). Drive a real `EditorView`; see
  `shared/notesEngine/src/taskListShortcut.test.ts` for the pattern (mount, dispatch a keydown,
  assert `state.doc`, assert rendered widgets). A pure `StateCommand` can also be exercised on a
  bare `EditorState` with a capturing `dispatch` — `listIndentExtension.test.ts` does both.
- **E2E**: `desktop/e2e/*.spec.ts` with `@playwright/test` `_electron` (see `task-checkbox.spec.ts`,
  `list-tab.spec.ts`): launch the built app, subscribe to `pageerror`/`console` errors, do what the
  user would do, read persisted state through `window.sync.db`. Start `startStubApi()` from
  `e2e/stubApi.ts` so the Notes screen has an API when nothing listens on :8080; if a real backend
  IS listening, the app syncs with it, so tag test content with a unique token and look rows up by
  it. Invert an assertion once to prove the spec can fail.
- **Backend**: Go `_test.go` next to the package; `go test ./...`.

<!-- parallels-score
typecheck: npm run typecheck
test: npm test
e2e: npm run test:e2e
go: cd backend && go vet ./... && go test ./...
docker: B="docker compose -p twozero2-score-backend -f backend/docker-compose.yml -f backend/docker-compose.local.yml"; D="docker compose -p twozero2-score-dev -f docker-compose.dev.yml"; $B build && $B up -d --wait && curl -fsS "http://$($B port twozero-api 8080)/health" && $B down -v --remove-orphans && $D build && $D up -d --wait && $D down -v --remove-orphans
invariants:
  - shared engines import no platform module (native access only through injected adapters / the shared/ui Bridge)
  - a new external import in shared/ is aliased in electron.vite.config.ts, tsconfig.web.json and vitest.config.ts
  - AGENTS.md is a symlink (git mode 120000) to CLAUDE.md
  - no .env committed or created in the checkout
-->
