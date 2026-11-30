# raven — agent brief

Self-hosted personal platform: Go API (`backend/`), Svelte + Tauri desktop (`desktop/`), the Svelte +
Capacitor iOS notes app "raven" (`mobile/raven/`), the native SwiftUI handwritten-notes iOS app "ravenh"
(`mobile/hnotes/`), the Svelte UI the first two render (`shared/ui/`), and the
framework-free engines every app shares (`shared/notesEngine`, `shared/graph`). Shared e2e
fixtures and matrices live in `tests/`, root helper scripts in `scripts/`.
Architecture and every past decision live in `.claude/memory-bank.md`; per-ticket history in
`.claude/plans/` (one file per ticket, YAML frontmatter, read the newest first). Don't paste either here.

## Checkout rules
- **There is no `.env` in this checkout and you must not create one.** Local dev needs no secrets:
  `IS_DEV=true` switches the backend/desktop to the throwaway `docker-compose.dev.yml` stack, and
  `backend/docker-compose.local.yml` carries local-only credentials for the prod compose file.
  (`desktop/.env` is optional and only ever holds `VITE_API_URL`; see `desktop/.env.example`.)
- **API URL at build time** (`shared/ui/src/lib/apiUrl.ts`, both apps' `vite.config.ts`): explicit
  `VITE_API_URL` → `http://localhost:8080` when `IS_DEV=true` (`VITE_IS_DEV` on mobile) → the
  production URL. A release build resolving to loopback prints a loud warning. Tests never see the
  prod default: both vitest configs pin `VITE_API_URL` to loopback, the e2e harnesses pin
  `testApiBaseUrl` to their fake API (desktop's fails a spec on any request leaving loopback), and
  the desktop self-test spec passes `RAVEN_TEST_API_URL` — keep that when adding a test that boots the app.
- A git worktree has no `node_modules`. `make link-deps` / `npm run link:deps` (both run
  `scripts/link-deps.mjs`) symlink the main checkout's `desktop/` and `mobile/raven/` node_modules,
  plus a root `node_modules` → `desktop/`'s so specs under `tests/` resolve `@playwright/test`;
  dirs that already have their own are skipped. The root `typecheck`, `test`, `check`, `test:e2e`,
  `build`, `check:mobile` and `test:e2e:mobile` scripts run it themselves via npm `pre*` hooks.
  Do not `npm install` per worktree (a worktree needs it only until the main checkout has its own
  `desktop/node_modules` / `mobile/raven/node_modules`).
- `AGENTS.md` is a symlink to this file — `make link-agents` (or `npm run link:agents`) repairs it;
  `git ls-files -s AGENTS.md` must show mode `120000`.
- Never commit `.parallels/` (runner state; root `.gitignore` covers it).

## Verification loop (run in this order, all from the repo root)
```bash
make link-deps                                  # once per worktree; idempotent (the npm scripts below also run it)
npm run typecheck                               # desktop: svelte-check over desktop/src + shared/ui. Bar: 0 errors / 0 warnings.
npm test                                        # desktop vitest (jsdom): desktop/src, shared/ui, shared/notesEngine, shared/graph. Bar: all green, 0 unhandled errors.
npm run test:rust                               # cargo test in desktop/src-tauri (SQLite, blobs, deep links, PDF, headless). Bar: green.
npm run test:e2e                                # tauri build --debug, then Playwright WebKit drives the BUILT frontend over desktop/e2e/harness.ts and the real binary (--self-test / --print-pdf). Bar: all green — a skip is NOT a pass.
npm run check:mobile                            # mobile: svelte-check 0/0 + vitest (hnotes store/sync on node:sqlite).
npm run test:e2e:mobile                         # vite build, then Playwright WebKit at a phone viewport over mobile/raven/e2e/harness.ts.
npm run test:ios                                # macOS + Xcode only: build, cap sync, simulator build, the app's native self-test, then the XCUITest gesture matrix (ios/App/ravenUITests).
npm run test:ravenh                             # macOS + Xcode only: build ravenh (mobile/hnotes) for the simulator, run its XCTest unit tests, UI smoke tests and the gesture matrix. Bar: green; no server contacted.
npm run test:ravennotes                         # macOS + Xcode only: build raven native (mobile/notes, the SwiftUI notes app) for the simulator, run its XCTest unit tests (store, sync replayed against golden files from shared/notesEngine) and UI tests. Bar: green; no server contacted.
npm run test:ravennotes:golden                  # the Swift notes app's golden files (mobile/notes/golden/expected) must match a fresh run of the TypeScript engine; `node scripts/notes-swift-golden/run.mjs --write` regenerates them after a shared/notesEngine change (then update the Swift port).
npm run test:ravennotes:sync                    # optional (Docker + Go + Xcode): raven native against the REAL Go API on a throwaway docker-compose.dev.yml stack (own -p, ephemeral loopback ports, token required, removed afterwards): ravenNotesUITests/RealApiTests on the simulator. Bar: 1 passed; a skip FAILS.
npm run test:sync                               # optional: the notes sync acceptance script against an isolated local API (SYNC_TEST_API_URL).
npm run check:tui                               # terminal app (tui/, Bun + TypeScript + OpenTUI): bun install --frozen-lockfile, tsc --noEmit, eslint --max-warnings 0, bun test (unit, screen snapshots, scripted flows, the pty suite on the app, desktop-parity tests in test/desktop), then test:tui:golden (expectations generated from shared/ in tui/golden/expected must match a fresh run). Bar: all green; a changed snapshot is a failure until reviewed (SNAP_UPDATE=1 rewrites them; review the diff).
npm run test:tui:perf                           # optional: builds the compiled binary (bun build --compile) and prints the terminal app's figures next to their budgets (keystroke, frame, launch, typing frames, binary size, memory, idle CPU, graph step / settle, index, search); plan 2026-11-19-raven-tui-bun-opentui §5.2 has them next to the Rust app's.
npm run test:tui:sync                           # optional (Docker + Go): the terminal app's sync against the real Go API on a throwaway docker-compose.dev.yml stack (own -p, ephemeral loopback ports, removed afterwards) with a second device running shared/notesEngine. Bar: 6 engine round trips + 1 on the real binary.
npm run test:tui:pdf                            # optional (needs the desktop debug build — `npm run test:e2e` or `cd desktop && npx tauri build --debug --no-bundle` makes it — or RAVEN_TUI_TEST_DESKTOP_BIN): the terminal app's "export pdf…" on the real binary in a pty, printed by the REAL `raven-desktop --print-pdf`, lines read back by pdf.js. Bar: 1 passed; a missing desktop binary FAILS.
(cd backend && go vet ./... && go test ./...)   # Bar: vet clean. (connections, notes, shared and sync have tests; every other package prints "no test files".)
```
`npm run check` = typecheck + test + test:rust. Each app's `package.json` has the same scripts
for running them from `desktop/` or `mobile/raven/` directly.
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
- The GUI (`make dev`, `make dev-desktop` — local stack with `IS_DEV=true`; `make dev-desktop-server`
  — the server in `desktop/.env`; `cd desktop && npm run tauri:dev`) is for humans watching.
- The headless proxy for agents is `npm run test:e2e`: Playwright's WebKit loads the built
  `desktop/dist/` with `window.__RAVEN_BRIDGE__` (`desktop/e2e/harness.ts`) standing in for the
  Rust side — node:sqlite + a blob dir in a temp data dir (isolated, never real data), recorded
  external opens / context menus / clipboard, PDF export through the real binary. Add a spec under
  `desktop/e2e/` for anything a user clicks.
- The real binary never shows a window when `RAVEN_HEADLESS=1` (`desktop/src-tauri/src/headless.rs`;
  `RAVEN_USER_DATA_DIR` and `RAVEN_TEST_API_URL` isolate its data and API — `--self-test` keeps the
  build's server unless `RAVEN_TEST_API_URL` pins a loopback one), so a self-test run must not
  steal the user's screen or focus.
- Mobile's headless proxy is `npm run test:e2e:mobile` (Playwright WebKit at a phone viewport over
  `mobile/raven/e2e/harness.ts`); `npm run test:ios` builds the real iOS app for the simulator and runs its
  native self-test there (see "Mobile" below).

## Invariants (break these and review/build fails)
- Shared engines (`shared/{notesEngine,graph}/src`) stay platform-agnostic: no platform module
  imports, no framework imports — every native capability comes in through an injected adapter
  (`configureSync`, the `Bridge` in `shared/ui/src/lib/platform.ts`). `shared/ui` is Svelte and
  DOM-only by design; it reaches Tauri/Capacitor only through that `Bridge`.
- Every external package `shared/` imports resolves through the alias list in `shared/ui/vite.ts`
  (`uiAliases` / `PINNED_PACKAGES` / `DEDUPE`, used by both apps' `vite.config.ts` and
  `vitest.config.ts`) **and** the `paths` maps in `desktop/tsconfig.json` and `mobile/raven/tsconfig.json`
  (same list, three places) — add a package to all three, pinned to the same version in both apps'
  `package.json`, or shared code breaks in one of them.
- Notes are local-first: never call the HTTP API for notes from UI code; go through the shared data
  layer (`shared/ui/src/lib/data.svelte.ts`: `useNotes`, `createNote`, `updateNote`, …) which
  writes SQLite via `shared/notesEngine/src/local/repo.ts` and lets the sync scheduler push.
- Backend: `updated_at` is set by DB trigger only; every list query filters `deleted_at IS NULL`;
  migrations are `.up.sql`/`.down.sql` pairs under `backend/internal/shared/migrations/` and run
  from `twozero-api` only.
- API auth is one shared bearer token: `RAVEN_API_TOKEN` (`backend/internal/shared/auth.go`,
  `RequireAPIToken`). Set → every `/api/*` route needs `Authorization: Bearer <token>` (401
  `UNAUTHORIZED` otherwise) except the Google OAuth callback and `GET /api/files/{id}/content|thumbnail`
  (the public share pages embed them); `/health` and `/share/…` mount at the root and stay open.
  Unset → open API + startup warning (never break an updating deployment). Clients keep the token
  per device (`twozero.apiToken` via `shared/ui/src/lib/config.ts` in desktop/mobile, Keychain in
  ravenh) and send it from `apiFetch`, the Bridge blob ops (Rust `blobs.rs`, Swift
  `TwozeroNativePlugin`, both e2e harnesses), the hnotes sync paths and ravenh's `ApiClient`; a 401
  surfaces as "api token rejected" in the sync status. Any new HTTP call to the API must send it.
- Editor keyboard shortcuts are CodeMirror `keymap` bindings: the keymaps live in
  `shared/notesEngine/src/editorExtensions.ts` (+ `taskListShortcut.ts`, `listIndentExtension.ts`)
  and `shared/ui/src/lib/editor/surface.ts` registers them (`Prec.high`, after strata-editor's
  defaults). Check `@codemirror/commands` `defaultKeymap` before claiming a key. Already claimed:
  `Mod-l` (task checkbox), `Tab`/`Shift-Tab` (list nesting), `Mod-a` (note select-all).

## Desktop (Svelte + Tauri, `desktop/`)
- Rust (`src-tauri/src`) owns the native half: `db.rs` (rusqlite), `blobs.rs` (+ `twozero-blob://`),
  `pdf.rs`, `files.rs`, `deep_link.rs`, `refine.rs` (the Anthropic key + call behind ✦ Refine),
  `headless.rs`. `src/lib/tauriBridge.ts` (the shared `Bridge`) is the only door to it; the
  screens themselves live in `shared/ui` (see below) and this package is the shell
  (`src/App.svelte`, `src/main.ts`, `src/app.css`).
- Tauri `identifier` `com.twozero.desktop.v2` names the app-data dir (`twozero.db`, `blobs/`;
  `twozero-dev.db` / `blobs-dev` under `IS_DEV=true`) — don't change it. The macOS/iOS icon is the
  Icon Composer file `src-tauri/icons/icon.icon`, compiled by `scripts/mac-icon.mjs` (needs Xcode 26+).
- Checks (from `desktop/`): `npm run typecheck` (svelte-check, 0/0) · `npm test` (vitest; also
  runs `shared/ui`, `shared/notesEngine`, `shared/graph`) · `npm run test:rust` (cargo) ·
  `npm run test:e2e` (builds the debug app, then Playwright WebKit over `e2e/harness.ts`, plus
  `--self-test` / `--print-pdf` on the real binary).

## Shared UI (`shared/ui/`)
- The Svelte components, screens and data layer desktop and mobile both render (alias `@ui`):
  `src/components` (ribbon, catalog, spotlight, link picker, menus), `src/features/{notes,graph,
  hnotes,settings}`, `src/lib` (`data.svelte.ts` queries/mutations, `query.svelte.ts` cache,
  `platform.ts` Bridge, `appState.svelte.ts`, `sync.ts`, `refine.svelte.ts`, `toast.svelte.ts`),
  `src/lib/editor` (the CodeMirror surface + extensions: wiki links, embeds, reference decorations,
  editable tables, inline title, select-all), `src/lib/attachments` (preview, PDF reader, blob
  runtime), `src/styles` (`global.css` tokens + Tailwind theme, `workspace.css`, `notes.css`,
  `refine.css`, `workspace-extras.css`) with `src/ui.css` as the entry each app's `app.css` imports
  after `@import 'tailwindcss'`. Tailwind scans `shared/ui/src` plus each app's `src`.
- Each app supplies a `Bridge` (`desktop/src/lib/tauriBridge.ts`, `mobile/raven/src/lib/capacitorBridge.ts`)
  and its own shell. Mobile-only hooks: `app.navigator` (screen-stack navigation),
  `configureHnoteSource` (local handwritten notes), `NotesList layout="full"`, `NoteEditor folding={false}`.
- `shared/ui/vite.ts` is the one alias list both apps' `vite.config.ts`/`vitest.config.ts` use; each
  app's `tsconfig.json` `paths` must match it. A new package imported by `shared/ui` goes in
  `PINNED_PACKAGES`, both apps' package.json (same pinned version) and both tsconfigs. The
  `react` / `react/jsx-runtime` aliases point at an inert stub (`src/lib/stubs/react.ts`) because
  strata-editor bundles a React wrapper we never render. Unit tests run in desktop's vitest.

## Mobile (Svelte + Capacitor, `mobile/raven/`)
- Core features only (simplified after the 2026-09-19 iPhone review): two tabs (Notes =
  shared explorer, Handwritten), a note screen (back, reading toggle, 6-button formatting bar,
  one 5-item actions sheet), the attachment screen, PencilKit notebooks with the page manager,
  and automatic sync for both. No graph, spotlight, tabs/history, outline or source mode on the
  phone — keep it that way unless asked. Row actions open by long-press (`src/lib/longPress.ts`).
  Built from `shared/ui`. `src/screens` are the phone layouts, `src/hnotes` the local-first
  handwritten store (async repo/hydrate/push over `hnotes.db`, its own DTO types in
  `src/hnotes/types.ts`), `src/lib/native.ts` the two app-local plugins in `ios/App/App/Native/`:
  `TwozeroNative` (SQLite, Documents/ blobs, PDF → share sheet, clipboard, links) and `HnoteCanvas`
  (the PencilKit view from `ios/App/App/Hnote/`, overlaid on the webview at a measured rect —
  hide it while a web sheet covers it). Register new native plugins in `MainViewController.swift`.
- Keeps the previous app's bundle id and on-device paths (`Documents/SQLite/*.db`, `Documents/files|
  hnotes/…`) so updates keep unsynced data — don't move them. App icon: `desktop/src-tauri/icons/
  icon.icon`, referenced by the Xcode project (`ios/App/App.xcodeproj`). `VITE_API_URL` (default
  prod, localhost under `VITE_IS_DEV=true`; `shared/ui/src/lib/apiUrl.ts`) and `VITE_IS_DEV` are
  baked in at build.
- Xcode naming: the target, its shared scheme (`xcshareddata/xcschemes/raven.xcscheme`), `PRODUCT_NAME`
  and the `.app` are `raven` (`capacitor.config.ts` `ios.scheme: 'raven'`, `scripts/ios.mjs`
  `-scheme raven`). The paths around them stay `ios/App/App.xcodeproj` and `ios/App/App/` because
  `@capacitor/cli` hardcodes them (`dist/config.js` `loadIOSConfig`: only `ios.path` and `ios.scheme`
  are configurable) — don't rename those or `cap sync`/`cap open` stop finding the project.
- Checks (from `mobile/raven/`): `npm run typecheck` (svelte-check 0/0) · `npm test` (vitest, node:sqlite)
  · `npm run test:e2e` (build + Playwright WebKit, 390×844, native plugins stood in by the harness)
  · `npm run test:ios` (build, `cap sync`, simulator build, then the app's `--raven-self-test`:
  SQLite, blobs, PDF, PencilKit, then the XCUITest gesture matrix in `ios/App/ravenUITests`;
  `node scripts/ios.mjs self-test|ui-test|test`). Root shortcuts: `npm run check:mobile`,
  `npm run test:e2e:mobile`, `npm run test:ios`.

## ravenh (native SwiftUI handwritten notes, `mobile/hnotes/`)
- The second iOS app (decision 2026-11-06: hnotes go fully native, notes stay Svelte; phase 2 removes
  the Handwritten tab from the Capacitor app; its directory rename landed as `mobile/` → `mobile/raven/`
  on 2026-11-07). Plan:
  `.claude/plans/2026-11-06-ravenh-app.md`. Open `mobile/hnotes/ravenh.xcodeproj`, scheme `ravenh`,
  ⌘R on an iPad/iPhone (iOS 17+). Bundle id `com.twozero.ravenh`, display name "ravenh", lowercase
  chrome, icon = `desktop/src-tauri/icons/icon.icon` (referenced by the project; compiled by Xcode's
  asset catalog, `ASSETCATALOG_COMPILER_APPICON_NAME=icon`). No third-party dependencies; no web view.
- Layout: `ravenh/App` (`RavenhApp`, `AppModel` — server URL/sync status/foreground push, `AppConfig`
  launch flags, `PageSaveQueue` = port of `mobile/raven/src/hnotes/saveQueue.ts`), `ravenh/Store` (raw
  `sqlite3` wrapper, `Schema.swift` = port of `store.ts` MIGRATIONS v1–v5 + `SCHEMA_REPAIRS` self-heal,
  `HnoteRepo` = `repo.ts`, `Blobs` = `files.ts` under `Documents/hnotes/<hnote>/<page>/…` mirroring the
  server keys), `ravenh/Sync` (`SyncClient` = `sync.ts`: hydrate once, blobs then one manifest, explicit
  bookmark edits; `ApiClient`), `ravenh/Canvas` (started as the Swift from `mobile/raven/ios/App/App/Hnote/` at #85, Freeform
  infinite canvas included, now ravenh's own: `HnotePageView` = one page, `TwozeroHnoteGroundView` =
  the notebook's scroll view of pages, `CanvasHost` = the SwiftUI host + load gate, `HnotePdf` =
  PDF import/export, and `Canvas/Model` = the canvas's pure model, see below), `ravenh/Screens` (one folder per feature, a view
  plus an `ObservableObject` view model that owns its state and actions: `Root/RootScreen` = the tab
  strip over the library or the front notebook; `Tabs/` = `NotebookTabs` (open/activate/close/prune,
  persisted through `TabPersistence` — UserDefaults `ravenh.tabs`, an in-memory twin for tests) +
  `NotebookTabStrip`; `Library/` = `LibraryModel` (section, search, sort `ravenh.sort`, open/create/
  bookmark/delete — delete also closes the tab) + `NotebookListScreen`; `PageManager/` = the GoodNotes
  "select pages" sheet: `PageManagerModel` (browse/select modes, selection, `PageAction`s) over the
  `PageManagerSource` protocol, which `NotebookModel` adopts in `NotebookModel+PageManager.swift` — the
  screen never touches `NotebookModel` directly; `NotebookScreen` (the notebook shell; `onBack`
  returns to the library, its tab stays open); `SettingsScreen`), `ravenh/UI` (the raven look:
  `Theme` = the tokens and type scale — dark-only, a softer charcoal than raven's desktop (ground
  #222224, chrome #2a2a2c, page `pageDark` #2b2b2b like GoodNotes' dark paper; the page manager is all
  raven violet `accent` — selected and current page, check badge, header and action tints — only
  delete is red, `actionDestructive`), with
  `Theme.UIKit` twins for UIKit/the canvas — same hex under both appearances — `Chrome` = header/back, icon,
  tool, pill, chip and sheet-row buttons with no press highlight, the bottom sheet + action sheet,
  the anchored row menu, the sync pill; `Lucide` draws raven's Lucide glyphs from their SVG data;
  `ThumbnailProvider` + `BlobThumbnail` = every page/cover thumbnail: ImageIO-downsampled off the
  main thread into an `NSCache`, keyed by the versioned `?v=` URL + pixel size, one decode per key,
  the template paper as placeholder). Sheets sit over a light flat dim (`Theme.backdrop`, drawn
  once by `RavenSheetModifier`, fades only) — never a blur or material (user decision 2026-11-08).
  The stock navigation bar is hidden; every screen draws raven's 48pt header. Restyle = edit
  `UI/Theme.swift` tokens, never hex in a screen; the canvas reads its colours from
  `CanvasPalette.current` (`ravenh/Canvas/Model/CanvasPalette.swift`), set from `Theme.UIKit.canvasPalette` in
  `RavenhApp.init` (the canvas never imports SwiftUI tokens). Its database is its own `Documents/SQLite/hnotes.db` in a fresh container — the
  server hydrates it; nothing migrates from the Capacitor app.
- ravenh's canvas has diverged from the Capacitor copy (user decision 2026-11-08; the Capacitor
  Handwritten tab goes in phase 2): fix canvas bugs in `ravenh/Canvas` on its own terms, and port to
  `mobile/raven/ios/App/App/Hnote/` only while that tab still ships and only if the bug exists there.
- Canvas layering (stroke → page → notebook), in `ravenh/Canvas/Model`: `Pen` (nib, colour, width) +
  `PenNib` (strategy: how a nib maps onto a PencilKit ink) + `PenFactory` (the one place a
  `PKInkingTool` is built, width × the page's baked zoom, clamped to the ink's `validWidthRange`);
  `PageBackground` (factory from the stored template string: fill + ruling none/grid/lined, draws on
  tile threads) over `PageGrid` (a FIXED cell count across the page — `.goodNotes` = 37.4 cells,
  ≈ 37.4 × 48.4 on Letter, lines 2/1688 of the page width — so the grid zooms with the page and
  is never a screen-point constant; the infinite canvas anchors it to its unit width + origin);
  `CanvasPalette` (colours + `inks`, white first: the user's GoodNotes sample #F3F3F3/#F7B382/
  #65B4F1/#FC7E9C); `NotebookLoadProgress` (every page's load state aggregated). PencilKit owns the
  strokes; a custom stroke renderer would plug in behind `PenFactory`. The GoodNotes "fountain pen,
  100 % sharpness, 50 % pressure" is approximated with PencilKit `.pen` at ×0.85 width — PencilKit's
  `.fountainPen` is an azimuth chisel and has no pressure-curve knob.
- Pen presets + image tool (canvas feedback rounds 2–3): GoodNotes-style, colours and widths are
  SEPARATE rows (`Canvas/Model/PenPresets.swift`): `ColorPresetStore` (swatches, defaults
  white/orange/blue/pink, add/recolour/remove, never empty, `ravenh.colorPresets.v1`) and
  `WidthPresetStore` (3 widths per kind, slider-editable; `.pen` 2/5/10 shared by the pen nibs,
  `.highlighter` 3/5/8 of its own; `ravenh.widthPresets.<kind>.v1`), both ObservableObjects with JSON
  + selection in UserDefaults, local only. `NotebookModel` composes the pen in hand = selected colour ×
  the nib's selected width. Round 2's combined `ravenh.toolPresets.v1` (`LegacyToolPreset`) migrates
  once into deduplicated colours/widths. Two toolbar popovers (round 4, `Screens/PenSettingsView.swift`, no
  scrolling): colour (`color-settings` → `ColorSettingsView`: swatches + colour wheel + brightness +
  system ColorPicker recolouring the selected swatch) and width (`width-settings` →
  `WidthSettingsView`: only the nib's 3 widths + slider); the nib is the pen tool's own popover
  (tap the pen in hand again → `PenNibSettingsView`). `Photos/RecentPhotos.swift`:
  `RecentPhotosProvider` over an injectable `PhotoLibrarySource` (PhotoKit; `-RAVENH_FAKE_PHOTOS
  1|limited|denied` = generated stand-in for UI tests) prefetches the 3 newest thumbnails when a
  notebook opens (never prompts; asks on the image tool's first open); denied → gallery (PHPicker) only.
- Canvas invariants: writing never re-sets a page's `PKDrawing` or remounts its canvas (a save only
  updates the model/preview; `HnotePageView.drawingReloadCount` / `canvasWindowAttachCount`,
  guarded by `ravenhUITests/WriteStabilityTests`), and preview export rasterizes ink off the main
  thread. The notebook is presented only when EVERY page (drawing, template, PDF, images) is
  loaded and laid out (`TwozeroHnoteGroundView.notebookLoadProgress`, reported as
  `pagesReady`/`pagesTotal`; `CanvasHost` shows a progress bar `hnote-loading-progress` until then;
  the timeout safety net re-arms on progress and the gate is latched — it never closes again).
  Zoom rubber-bands past its limits (`bouncesZoom`) and snaps back, pans bounce. A paged notebook's
  zoom floor is the FIT (`Canvas/Model/PageFit.swift`): the page is
  `PageFit.minimumPageWidthFraction` (0.65; 0.82 in round 4 was too big) of the viewport width, centred with equal side
  margins, its top flush under the tool bar (`tool-bar`; no top gap), pinching past it bounces
  back, and a viewport width change (rotation) refits a page at rest (a zoomed-in one keeps its zoom)
  — `GestureMatrixTests.testRestingFitIsCentredUnderTheBar` asserts page top == bar bottom and equal
  margins. Every page's PKCanvasView (infinite window AND paged pages) is viewport-sized (+25% margin,
  never past `HnotePageView.maxCanvasDrawablePixels`) and slides with the viewport
  (`HnotePageView.setCanvasVisibleRect`, synced by `TwozeroHnoteGroundView.syncCanvasViewports`):
  PencilKit draws a stroke in progress through a drawable the canvas's size and gets none past
  ~8192 px ("No drawable available; skipping frame") — the infinite window always was (#108), a
  paged page is past ≈3.2× zoom on a 13" iPad — and the ink on screen vanished/jumped mid-stroke.
- Home (`NotebookListScreen`): a GoodNotes grid of cards — page 1 as the cover (`Hnote.previewUrl`,
  which `HnoteRepo.refreshCoverPreview` keeps on page 1's preview and versions with the hnote's
  `updated_at`, so a re-rendered page 1 reloads; `Hnote.coverTemplate` = page 1's template for the
  placeholder), title, date and a visible ⋯ (`notebook-row-more`) that opens the same row menu
  (bookmark / delete) as the long-press and swipe left on the card (`notebook-row`; its
  accessibility value ends in `cover` once the preview is showing, `placeholder` otherwise). A
  notebook whose page 1 has never been saved on this device and arrived without a preview shows
  the placeholder until it is opened (opening saves a preview).
- Tabs (GoodNotes' document tabs): opening a notebook opens/activates its tab; only the front tab's
  `NotebookScreen` is alive (`.id(hnoteId)`, `leave()` flushes on switch); the strip shows once a
  notebook is open; the open tabs and the front one are restored on relaunch (`-RAVENH_RESET` clears
  them); tabs whose notebook is gone are pruned.
- Page manager actions: export (PDF share) and delete (confirms) — nothing else (user decision
  2026-11-08: copy and move were removed along with the repo's `duplicatePages`/`movePages`;
  GoodNotes' rotate and mark as seen would need page fields in the schema + sync); page
  bookmarks aren't in the schema either.
- Server: Settings → server url (default the prod URL, `AppConfig.defaultServerUrl`); the launch
  argument `-RAVEN_TEST_API_URL <url>` (or env var) pins it for a run. `-RAVENH_UI_TEST 1` exposes the
  "test ink" button, `-RAVENH_RESET 1` wipes Documents at launch. Under XCTest the app never syncs.
  `-RAVENH_GESTURE_LOG 1` (either app) NSLogs every touch begin/end with its `UITouch.type`, every
  canvas pan/pinch begin/end/refused, stroke begin/end, zoom bake and window placement as
  `HNOTE_GESTURE …` lines, each with PencilKit's drawing-recognizer state and the drawing policy.
- Canvas gestures (shared files): with a Pencil the canvas is `.pencilOnly` (`HnotePencilPresence`:
  the system "Only Draw with Apple Pencil" switch, or any Pencil ever seen — persisted) and ONE finger
  pans / pulls to add a page; without one (`.anyInput`: iPhone, Pencil-less iPad) PencilKit's own
  model applies — one finger inks, two fingers pan / pinch through the outer scroll view
  (`TwozeroHnoteGroundView.panTouchCount(for:)`). Palm protection is PencilKit's own arbitration,
  never a guess at the touch: the ground scroll view's pan and pinch require every live page's
  `PKCanvasView.drawingGestureRecognizer` to fail — answered to UIKit per attempt by
  `HnoteCanvasScrollView.gestureRecognizer(_:shouldRequireFailureOf:)` from the live page set
  (`isLiveDrawingRecognizer`), never a static `require(toFail:)`, which is permanent and would retain
  every deleted page's canvas — and are refused while PencilKit reports a stroke in progress
  (`HnoteCanvasScrollView.strokeActive` ← `canvasViewDidBeginUsingTool` / eraser / lasso); a stroke
  beginning mid-gesture stops the pan/pinch/deceleration/settle, and the zoom bake, settle and
  window slide wait for the Pencil to lift. No contact radii, no landing-time windows (the #97
  heuristics broke zoom + pan on device and are gone). Held-touch recognisers on a page (paste
  long-press, two-finger delete-page press) must recognise ALONGSIDE the document pan/pinch
  (`HeldPressYieldsToDocument`) — under UIKit's default exclusivity a resting finger that then moved
  was swallowed by them (the round-2 "barriers"); `testPanFollowsTheFingerAcrossPagesAndAfterZoom`
  measures finger-follow (`PanFollow`, `follow=`/`stalls=` in the readout). Any change here must keep
  `ravenhUITests/GestureMatrixTests` and `mobile/raven/ios/App/ravenUITests/GestureMatrixTests`
  (the same matrix through the web UI; pencil-only paged + infinite, and the `.anyInput` case: one
  finger inks, two pan, pinch zooms) green — both run in the test scripts below. The UI-test hooks
  (`-RAVENH_UI_TEST`, `-RAVENH_RESET`, the Capacitor `-RAVEN_TEST_API_URL`) exist in Debug builds
  only; both test scripts build Debug.
- Checks: `npm run test:ravenh` (= `node mobile/hnotes/scripts/test.mjs`; `unit`, `ui`, `matrix` or
  `build` as the argument; `RAVEN_SIMULATOR` picks the device; `RAVEN_IOS_VIDEO=<file.mp4>` records
  the UI run). `ravenhTests` = store (migrations, self-heal, repo), sync against an in-process
  `URLProtocol` mock (`TestStack.swift`), save queue, the canvas's own self-tests,
  `CanvasModelTests` (grid count/pitch/lines, background factory, palette seam, pens, load progress)
  and `LoadGateTests` (current page, every page, latch, timeout, failed blob);
  `ravenhUITests/WriteStabilityTests` = writing never reloads a drawing or remounts a canvas, and at
  the 5× zoom ceiling (paged + infinite) the ink on screen never moves or drops mid-stroke (a
  screenshot taken while the stroke is still down, `MultiTouch.perform(during:)`);
  `ravenhUITests/SmokeTests` = launch empty → create → ink → relaunch → the notebook reopens as the
  front tab, and
  settings shows the pinned server + failed sync; `ravenhUITests/RowActionsTests` = the list's
  row actions (plain gestures on the row, never a `Button` + gesture): hold ≥0.5 s or swipe left
  → anchored menu → bookmark flags the row / lists it under bookmarks, delete confirms then removes
  it, both land in the sync outbox (`outbox-readout`, UI-test-only) and survive a relaunch;
  `ravenhUITests/TabsTests` = open two notebooks → switch → close → relaunch restores the tabs
  and the front one, deleting a notebook closes its tab; `ravenhUITests/SelectPagesTests` = the
  page manager: numbered thumbs + current page, select mode header/action row, multi-select,
  select all, delete at once (no confirmation), exactly two evenly spread actions (export, delete), tap opens a page;
  `ravenhUITests/GestureMatrixTests` = real
  multi-finger touches (`MultiTouch.swift`, XCTest's event synthesizer) on a paged and an infinite
  notebook under `.pencilOnly` (`-hnote.pencilSeen 1`): one- and two-finger pans, pinch in/out,
  pinch→pan and pan→pinch in one gesture, pull-to-add, #95 centring, nothing moves while the
  "hold stroke" hook plays PencilKit's stroke-in-progress, and the test-ink hook lands after every
  step — all read through the `gesture-readout` label (`TwozeroHnoteGroundView.gestureReadout`).
  Never a production request.
  `ravenhUITests/ScreenshotTour` is opt-in (`TEST_RUNNER_RAVENH_SHOTS_DIR`): it walks every screen
  and writes PNGs for side-by-sides against the Capacitor app's `mobile/raven/e2e/ref-shots.mts`.

## raven native (native SwiftUI notes, `mobile/notes/`)
- The notes app in SwiftUI (owner request 2026-11-21, reversing "notes stay Svelte"; plan
  `.claude/plans/2026-11-21-raven-notes-swift.md`, built in phases). It lives NEXT TO the Capacitor app
  (`mobile/raven`) and ravenh until the owner switches: own bundle id `com.twozero.raven.native`,
  display name "raven native" (working name), own container, nothing migrates (the server hydrates
  it). Open `mobile/notes/ravenNotes.xcodeproj`, scheme `ravenNotes` (iOS 17+, iPhone + iPad). No
  third-party dependencies, no web view. The project uses file-system-synchronized groups: a new
  `.swift` file under `ravenNotes/`, `ravenNotesTests/` or `ravenNotesUITests/` is in its target
  without touching the pbxproj.
- **A Debug build never talks to production on its own**: `AppConfig.defaultServerUrl` is
  `http://localhost:8080` under `DEBUG` and the production URL in Release; the server is editable
  in the settings sheet (changing it drops the pull cursor). `-RAVEN_TEST_API_URL <url>` (launch
  argument or env) pins it for a run; `-RAVEN_RESET 1` wipes Documents/, settings and the stored
  token; inside the XCTest host (`AppConfig.isUnitTestHost`) the app model never starts a sync.
- Layout: `ravenNotes/Store` (`SQLiteDatabase` raw sqlite3; `NotesSchema` + `Titles` = ports of
  `shared/notesEngine/src/local/schema.ts` / `titles.ts`, same tables and `user_version`, file
  `Documents/SQLite/twozero.db`; `NotesRepo` = `repo.ts`; `BlobStore` / `FileBlobStore` = the blob
  cache under `Documents/files/{id}/…`), `ravenNotes/Sync` (`SyncEngine`, an actor = `sync/push.ts`
  + `pull.ts` + `scheduler.ts`, statement for statement; `SyncStatusStore` = `statusStore.ts`;
  `ApiClient` behind the `ApiTransport` protocol = `apiFetch.ts`; `ApiTokenStore` = the Keychain;
  `Wire` = `sync/wire.ts`), `ravenNotes/Engine` (framework-free ports: `EngineClock` = `nowISO`),
  `ravenNotes/App` (`AppModel`: the one state object, every write goes repo → `changed()` → debounced
  push; `AppConfig`), `ravenNotes/Screens` (`Root` = the navigation stack + first run, `NotesList` =
  `NotesListModel` + screen, `Note`, `Settings` = the sheet), `ravenNotes/UI` (`Theme` = raven's
  tokens from `mobile/raven/src/mobile.css`, never hex in a screen; `Chrome` = header, buttons, the
  bottom sheet / action sheet / anchored menu with no press highlight, the sync pill; `Lucide`).
  The UI kit started as a copy of ravenh's `UI/` and is this app's own (ravenh's palette diverged).
- **The editor is native, no web view** (`ravenNotes/Editor`): one `UITextView` on TextKit 1 holding
  the note's Markdown UNCHANGED; `MarkdownSyntax` (a line scanner, pure) says what is a mark, bold,
  a link, a task box, an embed; `MarkdownStyler` turns that into attributes only (marks are hidden
  away from the caret's line, dimmed on it); `MarkdownLayoutManager` paints what is not a glyph
  (checkboxes, bullets, code panels, quote bars, embedded pictures); `EditorCommands` = the
  formatting commands (ports of `formattingCommands.ts` / `taskListShortcut.ts`);
  `NoteEditorController` owns the view, taps and the formatting bar; `NotePDF` = "export pdf" (the
  same styler with `EditorTheme.print`, paginated into A4). Never replace text to style it; style
  inside one `beginEditing`/`endEditing` group when styling more than a line (9x slower without).
  `Screens/Note/NoteScreenModel` holds the save queue (`NoteDraft` = `noteDraft.svelte.ts`): a
  stored copy arriving from a sync replaces the open text only when nothing is unsaved.
- Attachments: `Engine/Attachments.swift` = ports of `attachmentTypes.ts` and the id / Markdown
  helpers of `attachments.ts` (golden-checked, `golden/cases/attachments.json`). A note embeds a
  file as `![name](<server>/api/files/{id}/content)` like the other apps; the bytes live in the blob
  cache and are fetched through `BlobStore` (bearer token, our origin only). `Screens/File` is the
  attachment screen (image, PDFKit, video, rename); the list's attachments section is
  `AttachmentCatalog.svelte`. Known gaps next to the phone app: tables, math, callouts and note
  embeds show as source; a picture shows as source while the caret is on its line.
- **`shared/notesEngine` stays the source of truth for data and sync.** The Swift port is checked
  against it, not against itself: `scripts/notes-swift-golden` runs the TypeScript repo and sync
  engine over node:sqlite against a scripted server (`mobile/notes/golden/cases/sync.json`: starting
  rows, local writes, sync runs with the server's replies, `during` = an edit landing mid-request)
  and writes what they did to `golden/expected/sync.json`; `ravenNotesTests/SyncGoldenTests`
  replays the cases and requires the same requests (order and bodies), rows, cursor, cached blobs
  and status. Schema and default titles are checked against `tui/golden/expected`. A change to
  `shared/notesEngine` sync/local code: regenerate (`run.mjs --write`), review the diff, port it.
- Any new HTTP call must go through `ApiTransport` / `BlobStore` so it carries the bearer token
  (our origin only) and tests can script it; UI code never calls the API for notes.
- Checks: `npm run test:ravennotes` (= `node mobile/notes/scripts/test.mjs`; `unit`, `ui` or `build`
  as an argument; `RAVEN_SIMULATOR`, `RAVEN_TEST_VERBOSE=1`, `RAVEN_IOS_VIDEO`). Unit tests use
  scripted transports (`ScriptedServer`) or an in-process URLProtocol (`MockServer`); UI tests pin
  `RAVEN_TEST_API_URL` to loopback. `mobile/notes/scripts/fake-api.mjs` is an in-memory stand-in
  for the sync routes on loopback (with `/__seed`, `/__state`, `/__config` test controls) for UI
  tests and for looking at the app with data (`scripts/demo-seed.json`). `npm run
  test:ravennotes:sync` (`scripts/sync-roundtrip.mjs`) is the one check against the real Go API
  (`ravenNotesUITests/RealApiTests`, which `test:ravennotes` leaves out). Do not edit Swift sources
  while a test run is still building: the run then tests a half-edited tree.

## Terminal app (Bun + TypeScript + OpenTUI, `tui/`)

- **Rebuilt in Bun + TypeScript on OpenTUI core** (owner 2026-11-19; plan
  `.claude/plans/2026-11-19-raven-tui-bun-opentui.md`; the Rust app is archived in
  `archive/raven-tui-rust/` (owner 2026-11-19: "archive the rust app, dont need to remove it") — not
  built, tested or referenced by any default path; `cargo build` inside it by hand, see its README).
  **The desktop app is the behaviour reference** (owner 2026-11-19): where the terminal app differs
  from desktop it is either a v2 terminal choice (vim keys, one page at a time, settings.toml,
  OpenAI refine, no connections, view-only graph) or a bug; plan §5.1 lists every area.
  Owner's TS rules: no `any` / `as` / `!`, Zod for outside data, Result unions, no comments, no
  floating promises; done = `tsc --noEmit && eslint . --max-warnings 0 && bun test` (`npm run check:tui`).
- Layout: `src/core` (no IO: editor core, vim engine, knowledge, tables, export HTML, images),
  `src/store` (bun:sqlite store, paths, settings.toml, state.json, the v1 move), `src/net` (the one
  HTTP client with the loopback guard, the API client, sync, OpenAI), `src/app` (the pure
  `update` — no IO, returns commands — pages, screens, keymaps, commands), `src/runtime` (OpenTUI
  screen, workers, carry-out of commands), `src/view` (the cell buffer drawn each frame and blitted
  into OpenTUI), `src/pages` (PDF pages via CoreGraphics / pdftoppm / qlmanage), `src/cli`
  (`settings`, `--self-test`). Tests: `tui/test` (`kit/` is the harness, fake API / OpenAI, the pty
  session on Bun.Terminal + @xterm/headless, and a graphics terminal emulator for kitty / sixel /
  iTerm2 pixels). Shared TypeScript is imported directly from `shared/` (refine, titles, schema,
  knowledge, graph model/degree/cohesion); the rest is held to `shared/` by `tui/golden`.
- The bullets below were written for the Rust app; the behaviour they describe is the TS app's
  too, and the Rust paths map as `raven-core` → `src/core`, `raven-store` → `src/store`,
  `raven-net` → `src/net`, `raven-tui` → `src/app` + `src/runtime`, `raven-pages` → `src/pages`,
  `raven-testkit` → `test/kit`, `tests/{flows,pty,screens}` → `test/{flows,pty,screens}`.
- raven in a terminal, **vim-first, one focus per page**: the list (notes ↔ hnotes) is the root,
  and Enter / `M` / an embed push the editor, the graph or the attachment viewer on a back stack.
  No tabs, no settings screen, no connections, no menus (v2, plan
  `.claude/plans/2026-11-15-raven-tui-v2.md`, all phases V1–V8 landed; v1 was
  `.claude/plans/2026-11-13-raven-tui.md`, its rows mapped in the V8 parity table). The owner's
  quick start is `tui/README.md`. `make tui` runs it with `IS_DEV=true`; `make install-tui` installs
  `~/.local/bin/raven-tui`. It never opens the desktop's database, and it is only ever the terminal
  app — desktop, iOS and the server keep their own behaviour (D2: Anthropic refine, Google, Linear).
- Verification: `npm run check:tui` (fmt, clippy `-D warnings`, every test, golden) is the bar for
  any change under `tui/`; `npm run test:tui:perf` for anything near a budget (v2 §7 "Budgets"; it
  prints the figures; memory is held to 80 MB as **live** memory — the physical footprint minus
  the freed pages libmalloc still holds, because the raw footprint flips between ~64 and ~90 MB
  from build to build with the same live heap, `perf/budgets.rs` `Memory`), `npm run test:tui:sync` when sync
  or the wire format changes, `npm run test:tui:pdf` when export changes. A snapshot change is a
  failure until reviewed (`INSTA_UPDATE=no`).
- **`~/.raven`** (v2 V1, `raven-store` `paths.rs`): `settings.toml` (what the owner edits: server_url,
  api_token, openai_api_key, `[refine]`, `[display]`, `[graph]`; created from `settings::TEMPLATE`,
  never rewritten except by `raven-tui settings set`), `raven.db`, `blobs/`, `state.json` (what raven
  remembers by itself — the old `twozero.*` keys that are not settings), `lock`, and `dev/` with the
  same layout for `IS_DEV=true` (a dev run touches only `dev/`). Dir 0700, files 0600
  (`raven_store::fsx`; a widened settings.toml is narrowed at start / reload and the status row says
  so). `RAVEN_USER_DATA_DIR` replaces `~/.raven` (every test sets it). A settings.toml that does not
  parse keeps the last good values and the status row says `settings.toml:<line>: …`; unknown keys
  warn once. The environment wins for its run and is never written (`RAVEN_API_URL`,
  `RAVEN_API_TOKEN`, `OPENAI_API_KEY`; `RAVEN_TEST_OPENAI_URL` pins refine to a loopback fake). `raven-tui settings` (edit in `$VISUAL`/`$EDITOR`/`vi`),
  `settings path`, `settings set <key> <value|->` (stdin; comments kept, `toml_edit`), `settings
  check`; in the app `:settings` runs `settings.edit` (`:settings check` says what is in use and
  syncs once): the runtime pauses the input thread (`InputControl`), leaves the alternate screen,
  runs the editor, comes back and `settings::reload` applies a changed server / token (sync restarts)
  or images mode. There is no settings screen and no connections (Google connect, the Linear title
  lookup) any more.
- **The move from v1** (`raven-store` `migrate.rs`, D3): on the first normal start of anything (app,
  `settings …`, `--self-test`; **never a dev run** — `IS_DEV=true` touches only `~/.raven/dev/`) when
  `~/.raven/raven.db` is missing and
  `~/Library/Application Support/com.twozero.tui` (`$XDG_DATA_HOME/raven-tui`; `RAVEN_TUI_LEGACY_DIR`
  in tests; never looked for when `RAVEN_USER_DATA_DIR` is set) exists: takes the v1 locks (a running
  v1 app refuses it), builds `~/.raven.migrating-<pid>/` (database copied raw with its `-wal` into a
  scratch file, then SQLite's backup API, integrity check, row counts and `sync_state` compared;
  blobs hard-linked; server/token → settings.toml; layout keys dropped; the Anthropic key left
  behind), renames it to `~/.raven`, then renames the v1 dir `com.twozero.tui.migrated-<date>` (kept).
  Nothing in the v1 dir is written before that last rename; a crash anywhere leaves it intact and
  the next start completes (`tests/migrate.rs` crashes at every `Step`; `tests/pty/settings_toml.rs`
  SIGKILLs the real binary at every step through `RAVEN_TUI_MIGRATION_KILL_AT`, honoured only with
  `RAVEN_TUI_LEGACY_DIR` set).
- Cargo workspace, six crates: `raven-core` (no IO: editor core, the vim engine, title rules, types), `raven-store`
  (rusqlite: schema v1–v4 ported from `shared/notesEngine/src/local/store.ts`, note repo, paths,
  `settings.toml`, `state.json`, the v1 migration), `raven-net` (server address + the one HTTP client factory; with
  `RAVEN_TUI_LOOPBACK_ONLY=1`, which the pty harness and `--self-test` set, it refuses and records
  any address that is not loopback; the OpenAI refine client), `raven-pages` (PDF pages to pixels),
  `raven-tui` (the app), `raven-testkit` (temp data dir, fake API / OpenAI, screen dumps, pty
  sessions, graphics decoding).
- `raven-tui`: `update` does no IO — it returns effects that `runtime.rs` and the worker threads
  (store, sync, index, graph, files, refine, export) carry out, and a frame is drawn only when
  something changed. A new page, command group or key table is a new file under `src/screens`,
  `src/commands` or `src/keymap` plus one line in that directory's `mod.rs`; every non-vim binding
  lives in `src/keymap`, every `:` command in `commands/ex.rs`'s `TABLES`.
- Rust reuses TypeScript by copy, with drift tests: `tui/golden/generate.ts` runs the TypeScript
  module over `tui/golden/cases`, the output is committed under `tui/golden/expected`, the Rust
  tests read it, and `npm run test:tui:golden` fails when a fresh run differs. A change to a ported
  TypeScript module (`store.ts` migrations, `titles.ts`) therefore needs the Rust port updated.
- Tests (all in `npm run check:tui`): unit tests next to the code; `tests/screens` (insta snapshots
  of a `TestBackend` at 120×40 and 80×24), `tests/flows` (keys and mouse into the real `App` on a
  real store with a paused clock, via `tests/support`), `tests/pty` (the built binary in a pty:
  start, quit, panic, resize, signals, `--self-test`, the create → type → quit → relaunch flow).
  Every test gets a fresh temp `RAVEN_USER_DATA_DIR`; `RAVEN_HEADLESS=1` makes the binary refuse
  to take over a terminal (only `--self-test` runs).
- The editor (`tui/crates/raven-core/src/editor`) is one buffer shown two ways (live preview, and
  every line as source with `:set raw`; reading mode went in v2): `scan.rs` keeps one record per line (what it is, and what it hands to the next
  line), `inline.rs` turns a line into styled spans, `layout.rs` wraps them into rows and is the
  only map between source offsets and screen cells — caret, selection and mouse all go through it.
  Rendering never changes the buffer. The ports of `formattingCommands.ts`, `taskListShortcut.ts`,
  `listIndentExtension.ts`, `listBulletStyle.ts`, `listHangingIndent.ts`, the fence helpers of
  `editorExtensions.ts` and CodeMirror's Enter / Backspace in markdown are held to CodeMirror by
  `tui/golden/editor.ts` (`golden/expected/editor.json`): change one of those and the port follows.
- The editor page is vim (v2 V5): `raven-core/src/vim` (the engine, held to `/usr/bin/vim` by
  `golden/vim.mjs`) edits the `Editor` through `vim::Buffer`, so vim's undo steps (one command,
  one insert session, one `.`, a macro run, a paste, a refine, a sync pull) are the editor's one
  history; `raven-tui/src/vim_editor.rs` feeds it the page's keys (Insert mode types through the
  editor core so lists, pairs, tables and `[[` keep working, told to the engine as typed), syncs
  the selection both ways, and carries out what it hands back (`R` refine, `K` peek, `Q`/`-` back,
  `gd`/Enter, `gr`, `gx`, `Ctrl-O`/`Ctrl-I`/`Ctrl-^` across notes, `z` folds, `:` commands via
  `commands::ex`). The rows in `keymap/editor.rs` are only what the page answers first (Insert /
  Visual formatting chords, Ctrl-L, redo on Ctrl-Shift-Z). Undo survives leaving a note
  (`shell::park`) and a relaunch: `~/.raven/undo/<note id>` (JSON, ≤ 1 000 steps / 2 MB, used only
  when its text hash matches, written with autosave on the store thread, deleted with the note).
  The cursor shape follows the mode (DECSCUSR; reset on exit). Tests type vim notation through
  `Harness::vim("A text<Esc>")`.
- Sync (`tui/crates/raven-net`: `sync.rs` is the port of `shared/notesEngine/src/sync/{push,pull,index}.ts`,
  `scheduler.rs` / `status.rs` of `scheduler.ts` / `statusStore.ts`; `raven-tui/src/sync_worker.rs`
  runs it off the UI thread). The terminal app is one more device with its own database and
  cursor. Server: `RAVEN_TEST_API_URL` (loopback only, pins the run) → `RAVEN_API_URL` →
  `server_url` in settings.toml → `http://localhost:8080` under `IS_DEV=true` → production
  (`server.rs`; its constants are checked against `apiUrl.ts`). Token: `RAVEN_API_TOKEN` wins and
  is never written; otherwise `api_token` in settings.toml (`raven-tui/src/settings.rs` applies the
  environment). It is a `Secret` (its `Debug` prints no value and it has no `Display`), sent as a
  bearer by `ApiClient` on API URLs only and never drawn. `:settings` opens settings.toml, `:sync`
  syncs now; the sync status is at the right of the page header (a click syncs) and a 401 reads "api token rejected · check settings". HTTPS is rustls (ring provider)
  verifying against the operating system's trust store; no OpenSSL.
- Sync tests never leave this machine: `raven-testkit`'s `FakeApi` models
  `backend/internal/sync/service.go` on a loopback port (`raven-net/tests/sync.rs` is
  `sync.test.ts` case for case; `tests/flows/{sync,settings_toml}.rs` and `tests/pty/{sync,settings_toml}.rs`
  are the desktop's `sync-conflict` / `api-token` specs), every test client is `LoopbackOnly`, and
  the pty tests read the process's sockets from the OS (`lsof`). `npm run test:tui:sync`
  (`tui/scripts/sync-roundtrip.mjs`) is the only run with a real server, and it builds it itself.
- More ports in `raven-core`, each held to its TypeScript original by a file of the same name
  under `tui/golden/` (`cases/*.json` in, `expected/*.json` out): `knowledge/` (`knowledge.ts`),
  `workspace.rs`, `date_groups.rs` (+ `time.rs`: the caller passes the time zone), `graph/`
  (`shared/graph` model, degree, cohesion, symbols), `share_links.rs`, `app_links.rs`. Positions in
  `knowledge` are byte offsets; `unit_of_byte` gives JavaScript's. Nothing on screen uses them yet.
- The note index is kept, not rebuilt (`knowledge::Indexer`), on its own thread
  (`raven-tui/src/index_worker.rs`): `App::set_notes` sends each new list, `App::ask_search` /
  `ask_quick_switch` send a query, and the answer comes back as `Event::Index` with the
  **generation** of its request — an answer to anything but the last request of its kind is
  dropped. `App.index` (an `Arc<NoteIndex>`) is one event behind `App.notes`; read notes through
  `index.snapshot()` when positions matter. Parse, resolve and search only on that thread.
  `npm run test:tui:perf` prints its figures on 5 000 generated notes.
- Sync safety rules added after the review of the sync phase (each has a test; keep them):
  - **The cursor belongs to one server.** `Engine::bind` calls `Store::bind_sync_server` before
    every push and pull (`sync_state` key `sync_server`). On another server the cursor goes back
    to 0 and deletions still queued are taken off the queue; nothing is deleted or overwritten
    on either server, and queued edits go up under the conflict-copy rule. The desktop has no
    such key and keeps its old cursor when its server changes.
  - **A dev run is its own world.** Under `IS_DEV=true` everything is under `~/.raven/dev/`
    (its own settings.toml, raven.db, blobs, state.json, lock), and the
    production server is never used: resolution skips it, settings.toml cannot name it, and the HTTP
    client refuses the host (`Policy::NoProduction`). Any other server keeps the order above.
  - **A synced row must be whole.** `wire.rs` requires `id`, `content`, `createdAt`, `updatedAt`
    and `isDeleted` (files: all but `isPinned` / `thumbnailUrl`); an answer without one fails to
    decode, stores nothing and leaves the cursor. Do not put `#[serde(default)]` back on them.
  - **The open note vanishing with unsaved text** becomes a "(conflict copy …)"
    (`StoreRequest::KeepCopy`, `App::set_notes`). A command that deletes the open note must
    close it first, or its text is kept as a copy too.
- **Pages** (v2 V3, `raven-tui/src/shell/`): one page has the screen, on a back stack instead of
  tabs (`shell::State::stack`, `Page::{List, Editor, Graph, Hnote, Viewer}`; `shell::push` /
  `back` / `replace_top`). The list is the root; Enter pushes the editor (or an hnote's pages),
  `M` the graph, an embed the attachment viewer.
  `App::note` exists only while the editor is on the stack: going back saves it, remembers where
  it was left (W10) and parks its undo (`shell::park` / `make_open`); a left note whose save is
  still on its way is kept in `shell.leaving` and becomes a conflict copy if a pull deletes it
  first (listed, not opened: `shell.quiet_copies`). Every page has the same two bottom rows
  (`screens/rows.rs`): the **status row** (mode, position, count / `g` being typed, hints that fit)
  and the **command row** (`:` / `/` while typed, a `y/n` question, else the newest message —
  `shell::toast::{success, error, info}` are its messages, cleared by the next key — else
  `App::notice`). `Layout` is `page` / `header` / `note` / `status_row` / `command_row`.
- **The list page** (`screens/list.rs`, `commands/list.rs`, `keymap/list.rs`): notes / hnotes
  (`Tab`) / `:trash`, newest `updated_at` first, no sort menu. Notes and hnotes fold under the
  desktop's date groups (owner 2026-11-16; `raven_core::date_groups`, the golden-held port of
  `dateGroups.ts`: today, yesterday, this week, last week, this month, a month, a year; header
  `today  3 notes`): `State::lines` is the rows with the headers between them (`list::Line`,
  `group_lines`), `selected` stays a row and `offset` is a line, so the keys step over headers;
  a held row keeps the group it had when the hold began (`held_times`). The row the editor
  came back from stays put (held order) until the list is opened fresh (`Tab`, `/`, `:trash`).
  `/` filters as you type (notes through the index thread's `searchNotes`, hnotes and trash on
  titles); `dd` trashes and `u` restores, `yy` copies `[[title]]`, `S` shares, `q` / `ZZ` quit.
  A note row starts with 🔒 (private) or 🌐 (public), as does the editor's header. Rows are
  rebuilt when a list arrives (read the selected id first: rows are positions in the source),
  never while drawing; times are `list::when` (`14:02`, `yesterday`, `mon`, `nov 9`).
- **Keys** (the owner's per-page map is `tui/README.md`; the full tables v2 §1.2–§1.5): a row has a
  `Context` and a `Mode` (`Binding::normal` for vim's normal mode; `Any` for popups) and, for `gg` / `dd` / `yy` / `zz` / `ZZ`, the key before
  it (`Binding::after`; `keymap::resolve_in` answers `Pending` for a first key). `App::on_key`
  reads counts on the list (`App::take_count`). `?` / `:help` show the page's keys from the table
  (`shell::help::lines(page)`). There is no ⌥Space search any more (owner 2026-11-16: `/` is
  the one search key; Alt-Space and U+00A0 are bound to nothing). **`:` commands** are their own registry
  (`commands/ex.rs`: name, shortest prefix, `run(app, args, bang)`; add a table to `TABLES`):
  `:q :qa :wq :x :w :sync :settings [check] :trash :help :refine :export :share :unshare :link
  :open :rename :table :attach :reuse :{n}`.
- ✦ Refine and "export pdf…" (phase 10). `raven-core::refine` is the port of
  `shared/notesEngine/src/refine.ts` (manager, chunking, tidying, report; `golden/refine.ts`) and
  `raven-core::export` of `markdownToHtml` / `buildNoteHtml` (`golden/exportHtml.ts`, byte for byte;
  math stays LaTeX in a `<code>`). **Refine runs on OpenAI** (v2 V2; desktop, iOS and server keep
  Claude, D2): `raven-net/src/refine/` is the Responses API client — `POST /v1/responses` with
  `stream: true` and the body `{model, instructions, input, reasoning: {effort}, max_output_tokens:
  16000, store: false, stream}` (`request_body`; the refine rules are `instructions`), the key as
  `Authorization: Bearer` only, a free key check once a session (`GET /v1/models/{model}`), the
  SSE decoder (`response.output_text.delta`, `response.completed` usage; `response.incomplete` /
  `failed` / `error` / a refusal and a stream ending without `completed` are errors), the error
  sentences (401 key, 404 model, 429 quota vs rate limit, 5xx, no network, no key) and the usage
  line with the `gpt-6-luna` list price (`wire.rs`; other models show no price). There is no
  Anthropic client or desktop drift test any more. The app side: `raven-tui/src/refine.rs` (start,
  `configure` on a settings.toml reload, apply as one edit through
  `Editor::replace_range`, revert, off-screen toasts — called at the end of every `App::update`)
  and `refine_worker.rs` (the thread that talks to OpenAI; one run at a time, a cancel flag;
  `RefineRequest::Configure` carries a new key / model / effort);
  `export.rs` (the path prompt that stands in for the save dialog) and `export_worker.rs` (HTML,
  then `raven-desktop --print-pdf in.html out.pdf` on a scratch `RAVEN_USER_DATA_DIR`, which pins
  that binary to loopback; no desktop binary → the `.html` is saved and opened in the browser).
  `screens/strip.rs` draws the bar on the note pane's last row (refine status, usage, the prompt)
  and the shimmer (10 Hz, only while a pane shows a note being refined — the one timer this adds).
  Keys: `R` refine (visual mode: the selection; again while running: cancel), `u` reverts it (one
  undo step), Esc cancels or closes the bar; `:refine`, `:export [path]`, `:unshare`, `:link`
  are the commands. Vim's Replace mode is `gR`.
- **Share settings** (owner 2026-11-16, `share.rs`): `S` on the editor (the engine's
  `AppKey::Share`, `vim::SHIFT_S_IS_SHARE`; vim's `S` is `cc`, which stays — the vim golden
  types `S` into vim for those cases, `vimKeys`) and on a note row of the list, or `:share`,
  opens `Popup::Share`: the desktop note menu's share section — "make public" / "make
  private" (`p`), "open in browser" (`o`, listed only while public), "export as pdf…" (`e`;
  from the list it opens the note first, the prompt is the editor's). The switch is the same
  local write as before (`StoreRequest::SetPublic`, pushed as `isPublic` by `POST
  /api/sync/push` with the api token, as the desktop's `updateNote` + push); "copy link"
  stays `:link` only (the desktop note menu has none). Tests: `flows/note_public_link.rs` on
  the loopback fake API (token required).
- The OpenAI key: `OPENAI_API_KEY` wins for a run and is never written; otherwise
  `openai_api_key` in settings.toml (0600), set with `raven-tui settings set openai_api_key -`
  (stdin) or by editing the file; `[refine] model` (default `gpt-6-luna`) and `effort` (default
  `low`) sit beside it. A save is applied without a restart (`settings::reload` →
  `refine::configure`); a new key or model is checked again. `raven-tui settings check` probes
  the key with the same free request. No key file exists any more (`TokenStore` is gone; the v1
  migration leaves the old Anthropic key behind). The key is a `Secret`: never in a log, a
  `Debug` or the terminal's output (`tests/pty/refine.rs` greps the session's bytes).
- **No test reaches OpenAI (or Anthropic).** `raven-testkit`'s `FakeOpenAi` answers
  `GET /v1/models/{id}` and streams `POST /v1/responses` on loopback, with scripted replies,
  refused keys, unknown models, HTTP failures and stream endings, and records every call; a run
  finds it through `RAVEN_TEST_OPENAI_URL` (loopback only — anything else is ignored), and naming
  it, like `RAVEN_TEST_API_URL`, turns the loopback guard on. Under the guard (always on in
  `raven-net`'s unit tests and in every pty session) `api.openai.com` is refused before a socket
  opens (`raven-net` refine unit test, `refine_worker` unit test, `tests/flows/note_refine.rs`,
  `tests/pty/refine.rs` with `lsof`). A test that refines must start a `FakeOpenAi`. Pty sessions get `RAVEN_DESKTOP_BIN=none` and
  `RAVEN_TUI_OPENER=none`, so no test prints with the installed desktop app or starts a browser;
  only `npm run test:tui:pdf` runs a real desktop binary, and it must be named or built here.
- The graph page (`raven-tui/src/graph/`, phase 7; view only since v2 V7). `sim.rs` is d3-force's tick over flat `f32`
  arrays — link springs, the repel on a Z-order quadtree (θ² = 0.81), the centring step,
  `raven_core::graph::apply_cohesion`, the velocity step — and is held to the real thing by
  `tui/golden/graphSim.ts`, which runs `d3-force-3d` from `desktop/node_modules` with
  `shared/graph/src/cohesion.ts` (position by position with θ = 0, by shape with the quadtree):
  change a force and regenerate. `worker.rs` is the graph thread: it builds the model
  (`raven_core::graph::build_graph` over the index — never on the UI thread), steps 8 ticks per
  33 ms frame and sends `Event::Graph` (a `Built` model, then `Frame`s of positions) until the
  layout rests; then it blocks on its channel, and it is paused while the page is not on top. **Nothing
  in the graph may add a timer or a poll**: `graph::after_update` (the end of every `App::update`)
  sends a `Load` only when the index, the settings or the page changed, and `tests/perf/graph.rs`
  fails if the settled process uses CPU. `canvas.rs` draws braille links, glyph nodes (the lit one
  `◉`) and names, dims what the `/` filter does not match, and resolves the pointer; `screen.rs`
  the page (`‹ notes  graph`, the counts, the canvas), its status row text (`VIEW  ◉ node · n
  links`, hints) and the pointer (drag pans, wheel zooms, hover lights, click focuses, double
  click opens — no node drag); `mod.rs` the state and what a node does (Enter: note → editor
  page, back returns to the graph; hnote → its pages; tag → the list filtered `tag:x`; a missing
  target creates nothing). What it shows is `[graph]` of settings.toml (`graph::configure` at
  launch and on every reload; tags, attachments, orphans, labels 0/1/2), nothing in state.json;
  there is no settings pane, saved view, colour group, browser or subgraph link (v2 §6). Keys:
  `keymap/graph.rs` (hjkl/arrows pan, HJKL faster, `+ = -` zoom, `0` recentre, Tab/`n`
  Shift-Tab/`N` by degree, Shift-arrows the nearest node that way, `/` filter, Enter, `q`/Esc).
  Handwritten notes, stored files and authored links join the graph in `worker::build`. A test
  drives the thread's state inline (`Harness::graph`: answer, then settle); `[graph]` in a test
  is `Harness::set_setting("graph.…")` then `:settings` or a relaunch.
- Attachments and images (`raven-tui/src/attach/`, phase 8). `worker.rs` is the files thread:
  imports (`Store::create_file_from_bytes` into the blob cache), image decoding and scaling
  through `ratatui-image`, PDF text and outline (`pdf-extract`), save-as, the picture clipboard
  (`arboard`), path completion. **The UI thread reads no file and decodes nothing**: `update`
  returns `Command::Files`, and what a frame lacked (a picture at a size, a PDF's text) is noted
  while drawing (`attach::State::picture_of` / `info_of`) and sent after the frame
  (`take_wanted`, in `runtime.rs` and `Harness::draw`). The thread never talks to the server: a
  file whose blob is not cached is "attachment unavailable. retry when connected.", the retry is
  a sync run, and `attach::on_sync` asks again after it. `probe.rs` finds the terminal's
  graphics (kitty / iTerm2 / sixel / half-blocks): the question is written **after the first
  frame**, the input thread reads the answers for at most 150 ms before crossterm sees a byte,
  and the answer is kept per terminal in `state.json` (`twozero.tui.graphics`);
  `RAVEN_TUI_IMAGES`, `[display] images` in settings.toml or `twozero.tui.images` forces a mode (`raven-testkit`'s pty sessions set
  `halfblocks`, so no test waits on the probe unless it sets `auto` and answers as a terminal).
  `embed.rs` answers the editor's "how many rows under this line" (`Editor::set_embed_rows`,
  from what the files thread has reported — never from a file) and paints those rows;
  `dialog.rs` is the path prompts, rename, the reuse picker and a row's actions (one modal
  screen, `Context::Dialog`); `viewer.rs` the attachment viewer page
  (there is no attachments catalog: files live in their notes, `:attach` / `:reuse`). The text helpers
  (`raven_core::attachments`: kinds, `|W` / `|WxH`, file links) are held to the TypeScript by
  `tui/golden/attachments.ts`. A test drives the thread's state inline (`Harness::files`), with
  a picture clipboard that records (`Harness::pictures`); `tests/pty/images.rs` plays kitty,
  iTerm2 and a sixel terminal and reads the bytes.
- **Images and PDF pages as pixels (v2 V6).** PDF pages are rendered by the `raven-pages` crate
  (`PageRenderer` / `Document`: CoreGraphics on macOS through `objc2-core-graphics` — the
  workspace's one `unsafe` call, `CGBitmapContextCreate` with a null buffer, which is why the
  crate has its own `[lints]`; `pdftoppm` + `pdfinfo` where installed; `qlmanage -t` for page 1
  as the last resort; none → the text layer). `RAVEN_TUI_PDF_RENDERER=coregraphics|pdftoppm|
  qlmanage|none` keeps one (tests take the Linux path with it). The files thread caches rendered
  pages (64 MB in memory by (file, page, px width); the slow renderers' pages also under
  `blobs/files/{id}/pages/`) and renders the pages either side while idle (`Worker::idle`).
  `encode.rs` builds every protocol itself — **never ratatui-image's `Picker` constructors for
  kitty / iTerm2 / half-blocks**: they run `tmux set -p allow-passthrough on` inside tmux.
  Inside tmux raven asks nothing; with `allow-passthrough` on (`tmux display -p
  '#{allow-passthrough}'`, or `RAVEN_TUI_TMUX_PASSTHROUGH=1|0`) the outer terminal is read from
  its environment (`GHOSTTY_RESOURCES_DIR`, `KITTY_WINDOW_ID`, `LC_TERMINAL`, `ITERM_SESSION_ID`,
  `WEZTERM_EXECUTABLE`) and escapes are wrapped `ESC P tmux;…`; without it, half-blocks. The
  viewer draws a **strip** (`worker::Strip`: the source at the zoom's width, as tall as that
  makes it, cut to the page's columns, banded when very tall), so scrolling sends nothing new.
  Keys are v2 §1.5 (`keymap/attach.rs`, `keymap/hnotes.rs`); the hnote page is the hnote
  column (`hnotes/pane.rs`), each preview on its imported background when it is ink only
  (`worker::on_background`, `|bg=` in the source name). **Quick Look**: `qlmanage -p` spawned
  detached (no stdio), its pid kept; Space / Esc / q in raven, leaving the viewer, quitting and a
  panic close it (`close_quick_look_now`). Tests never launch it: the opener `None` records
  (`Worker::quick_looks`), `RAVEN_TUI_OPENER` gets the same arguments (`-p <files>`, `-R <file>`
  for `F`). D7: Enter on an attachment (`attach::enter_line`, the seam the editor page calls) is
  the viewer on pixels and Quick Look on half-blocks (macOS), `[display] enter_on_attachment`
  overrides; `[display] inline_max_rows` caps an embed. `tests/pty/graphics.rs` decodes what the
  real binary sends to Ghostty / kitty / iTerm2 / WezTerm / sixel / tmux-passthrough back into
  pixels (`raven_testkit::graphics`) and compares them with the sources.
- **Scrolling past pictures** (owner 2026-11-16, "the wheel breaks on pages with images"). Two
  causes, both fixed: (1) the editor's wheel had its own path — `Action::Scroll` by rows, then a
  hand-made cursor clamp that put the top back to the start of its line with `set_scroll_line`,
  so inside a picture (one line, many rows) a notch went nowhere or jumped the whole picture and
  a cursor left on its line pulled the view back on the next key. Now a notch is the engine's
  `3 Ctrl-E` / `3 Ctrl-Y` (`Vim::scroll_lines`), and every line scroll — keys and wheel — goes
  through `vim_editor::follow_view`, which puts the cursor on a line the editor really shows
  (`Vim::keep_cursor_in`). (2) ratatui-image's `SlicedImage` drew iTerm2 rows and sixel bands
  for a picture cut at both ends `skip` rows too many, past its area (onto the status rows; a
  sixel past the last row scrolls a real screen) — the viewer's tall pages, by key or wheel.
  `encode::Rows::render` draws iTerm2 rows and sixel bands itself (`SixelBands`: the sixel split
  into six-pixel bands, sent from the first band inside the area to the last) and keeps
  `SlicedImage` for kitty and half-blocks, which crop right. `raven_testkit::term::Screen`
  replays the bytes as a graphics terminal shows them (kitty placeholders resolved as kitty /
  Ghostty render them, iTerm2 / sixel pixels cleared by text over them); `tests/pty/
  wheel_pictures.rs` scrolls the real binary by wheel and by keys under kitty, iTerm2 and sixel
  and needs the same text and pixels, nothing outside the picture's rows, no overflow.
- **Headings and colours** (owner 2026-11-16). No background colour of raven's own: `Theme::bg`
  and `panel` are `Color::Reset` (the terminal's), only selection-like things paint one (the
  selected row, selected text, find matches, `==highlight==`, tags). Heading levels are styled
  apart (`headings::style`: `#` bold accent underlined + its rule, `##` bold accent, `###` bold).
  Where the terminal sizes text (the kitty text-sizing protocol, OSC 66 — kitty 0.40+; found by
  `probe::TEXT_SIZING_QUERY`, the protocol's own CPR test, cached per terminal as `textSizing`;
  an older cache entry is asked again; `RAVEN_TUI_TEXT_SIZING=on|off` overrides) `#` is 3× and
  `##` 2× (`headings::SIZED`): `Editor::set_heading_scales` → `Layout::scale` lays the heading
  out at that size when it fits on one row (else the next size down; never in source form),
  every segment's cells multiplied and `scale - 1` virtual rows under it, so caret, motions,
  selection and clicks go through the same map; `headings::paint_sized` writes each character
  as `ESC ] 66 ; s=N ; c BEL` in its first cell, the cells it covers `Skip`. A sized row whose
  rows do not all fit on screen is drawn plain. After the probe the screen is cleared and
  redrawn (`App::clear_screen`). Tests: `raven-core` `tests_live::sized_headings…`,
  `tests/pty/headings.rs` (the bytes and the cursor on the real binary, sized and not).
- Links, embeds, tables, folding (phase 6), all inside the editor core: `links.rs` resolves a
  line's links against the index the app hands in (`Editor::set_index`, called for both panes
  after every event) and says what following one asks (`Follow`; the note pane runs it through
  `App::open_note`); `complete.rs` is the `[[` list; `paste.rs` the app-link paste (the Linear
  title lookup went with the connections in v2 V1; the link is still written `[WAB-217](url)`); `table.rs`
  (on the port `raven_core::tables`) lays a table out as a grid of cells, the caret's cell alone
  showing source; `embed.rs` draws a whole-line `![[note]]` from a second `Editor` in reading
  mode (virtual rows; a click on its title opens the note); `fold.rs` keeps folds as char ranges
  mapped through every `splice` — hidden lines have no rows, and `row_before` / `row_after` skip
  them. A rename rewrites other notes with `knowledge::rename_references` in the same store write
  (golden-tested against `knowledge.ts`). Keys are vim's: `:rename`, `gd` / Enter follow, `gr`
  backlinks, `za zo zc zA zR zM` folds; Shift-Enter (Alt-b) a line break in a table cell.
- Using it and shipping it (phase 11). `make install-tui` builds the release binary and copies it
  to `~/.local/bin/raven-tui` (`BINDIR=…` elsewhere; `tui/scripts/install.sh`): one file, never
  the data dir or a setting — test it only into a temp `HOME` (`tests/pty/install.rs` does). The
  v2 parity table (every v2 §6 and v1 §1 row: kept / removed / replaced, with its test), the
  budget figures and the terminal recordings are the V8 PR and v2 §9 "V8 findings"; the
  recordings are pty runs per `TERM` / `TERM_PROGRAM` with the graphics escapes decoded back to
  PNGs — nobody has looked at a real graphics screen. Rules
  that phase added, each with a test: **one app a data dir** (`DataDir::lock`, an advisory lock
  on `lock` / `lock-dev`, taken in `runtime::run` before the terminal) — so a test must not start
  two apps on one temp dir; **no RGB on a 256-colour terminal** (`Theme::fit` runs last in
  `App::view`; draw colours through the theme, `theme.rgb` for any other); the **terminal title**
  follows the page (`App::window_title`, OSC 2, pushed / popped with XTWINOPS 22 / 23);
  **Ctrl-V over OSC 52** pastes the run's own last copy (`clipboard::Osc52`). The harness
  can hold saves on their way to the store (`Harness::hold_saves` / `answer_saves`) to reproduce
  races with the store thread. `npm run test:tui:perf` also measures memory at 5 000 notes
  (macOS physical footprint), the whole app's idle CPU and a never-run binary's first launch.
- Undo and handwritten previews (fix 2026-11-14). **Undo is per note**: a note leaving the editor
  parks its history (`shell::park` → `shell.histories`, `Editor::take_history`), and the next
  editor on the same text adopts it (`make_open`, `Editor::adopt_history`); undo files carry it
  across relaunches (above). Redo is vim's `Ctrl-R`; in Insert mode `Ctrl-Y` everywhere and
  Ctrl-Shift-Z only with the kitty protocol (Apple Terminal sends Ctrl-Shift-Z as Ctrl-Z and keeps
  ⌘ for itself; with the kitty protocol Super (⌘) reads as Ctrl, `Chord::from_event`). The `?`
  overlay marks kitty-only chords with †. **Handwritten pages in
  half-blocks** are shrunk by `attach/ink.rs` (a block with ink becomes the ink, else the paper),
  never by ratatui-image's averaging, which washes strokes out; `p` / Enter preview a page
  full-screen, `o` opens a temp .png copy with the system viewer. Page fixtures must have strokes (`raven_testkit::pages`), never flat bands.

## How to write a test here
- **Unit / integration**: `*.test.ts` next to the code under `desktop/src`, `shared/ui/src`,
  `shared/notesEngine/src` or `shared/graph/src` — `desktop/vitest.config.ts` runs all four (jsdom;
  `desktop/vitest.setup.ts` stubs the layout APIs CodeMirror needs). Mobile-only modules
  (`mobile/raven/src`) run in `mobile/raven/vitest.config.ts`. Drive a real `EditorView`; see
  `shared/notesEngine/src/taskListShortcut.test.ts` for the pattern (mount, dispatch a keydown,
  assert `state.doc`, assert rendered widgets). A pure `StateCommand` can also be exercised on a
  bare `EditorState` with a capturing `dispatch` — `listIndentExtension.test.ts` does both.
- **E2E (desktop)**: `desktop/e2e/*.spec.ts` with `@playwright/test` over `e2e/harness.ts`
  (`launch()`, `seedNotes()`, `noteContent()`, `setNoteMode()`; see `task-checkbox.spec.ts`,
  `list-tab.spec.ts`): subscribe to `pageerror`/`console` errors, do what the user would do, read
  persisted state through `window.sync.db`. Pass `launch({ api })` to answer API calls the screen
  makes; the harness records `openExternal`, `contextMenu` and clipboard writes so a spec can
  assert on them. Tag test content with a unique token. Invert an assertion once to prove the spec
  can fail. Behaviour both apps share can go in `tests/` (`tableNavigation.ts` is the pattern) and
  be driven from both `desktop/e2e` and `mobile/raven/e2e`.
- **E2E (mobile)**: `mobile/raven/e2e/*.spec.ts` over `mobile/raven/e2e/harness.ts` (same idea, phone viewport,
  native plugins stood in). Anything that needs the real PencilKit/SQLite plugins goes in the app's
  native self-test (`npm run test:ios`); real touches on the PencilKit canvas go in the XCUITest
  target `mobile/raven/ios/App/ravenUITests` (`node scripts/ios.mjs ui-test`; `-RAVENH_UI_TEST 1`
  makes `HnoteCanvasPlugin` lay the test-ink / hold-stroke / `gesture-readout` strip over the canvas,
  `-RAVEN_TEST_API_URL` pins the API).
- **Backend**: Go `_test.go` next to the package; `go test ./...`.

<!-- parallels-score
typecheck: npm run typecheck
test: npm test
rust: npm run test:rust
e2e: npm run test:e2e
mobile: npm run check:mobile && npm run test:e2e:mobile
go: cd backend && go vet ./... && go test ./...
docker: B="docker compose -p raven-score-backend -f backend/docker-compose.yml -f backend/docker-compose.local.yml"; D="docker compose -p raven-score-dev -f docker-compose.dev.yml"; $B build && $B up -d --wait && curl -fsS "http://$($B port twozero-api 8080)/health" && $B down -v --remove-orphans && $D build && $D up -d --wait && $D down -v --remove-orphans
invariants:
  - shared engines import no platform or framework module (native access only through injected adapters / the shared/ui Bridge)
  - a new external import in shared/ is aliased in shared/ui/vite.ts (uiAliases/PINNED_PACKAGES), desktop/tsconfig.json and mobile/raven/tsconfig.json
  - AGENTS.md is a symlink (git mode 120000) to CLAUDE.md
  - no .env committed or created in the checkout
-->
