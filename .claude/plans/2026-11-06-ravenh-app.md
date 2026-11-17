---
id: feat-ravenh-app
date: 2026-11-06
status: phase 1 implemented
builds_on: [feat-hnote-page-types-infinite, feat-hnotes-core-polish-v2, fix-hnote-infinite-freeform, hnotes-schema-self-heal]
---

# ravenh — the native SwiftUI handwritten-notes app (phase 1)

Owner's decision (2026-11-06): the Capacitor handwritten-notes experience is
glitchy — a PencilKit view overlaid on a webview at a measured rect, hidden
while sheets cover it, driven through a plugin. Handwritten notes move to a
**separate native iOS app**; notes stay Svelte + Capacitor. Both sync to the
same Go/Postgres server; no backend change in this phase. Naming: "ravenh"
is the *app* name (bundle id `com.twozero.ravenh`, display name `ravenh`,
lowercase chrome), the directory is `mobile/hnotes/`. Phase 2 renames the
Capacitor app's directory to `mobile/notes`.

Phase 1 = one PR: scaffold + store + sync + list + notebook drawing +
templates + page manager + settings + tests. The Capacitor app (`mobile/`),
`backend/` and the shared packages are untouched.

## Layout (`mobile/hnotes/`)

```
ravenh.xcodeproj            hand-written pbxproj, three targets: ravenh, ravenhTests, ravenhUITests
ravenh/App                  RavenhApp (entry, scene phase → foreground push), AppModel (server URL,
                            sync status, hydrate-once, push on change/foreground), AppConfig (launch
                            flags), PageSaveQueue (port of mobile/src/hnotes/saveQueue.ts)
ravenh/Store                SQLiteDatabase (raw sqlite3 wrapper), Schema (store.ts MIGRATIONS v1–v5 +
                            SCHEMA_REPAIRS self-heal), HnoteRepo (repo.ts), Blobs (files.ts), Models (types.ts)
ravenh/Sync                 ApiClient (URLSession, injectable URLProtocol), SyncClient (sync.ts)
ravenh/Canvas               HnotePageView, TwozeroHnoteGroundView, HnotePageRecord, ExpoCompat copied
                            from mobile/ios/App/App/Hnote/ (#85 Freeform version); CanvasHost = the
                            HnoteCanvas plugin minus Capacitor; HnotePdf = the plugin's PDF import/export
ravenh/Screens              NotebookListScreen, CreateNotebookSheet, NotebookScreen (+ NotebookModel),
                            PageManagerScreen, SettingsScreen
ravenhTests                 StoreTests, SyncTests, PageSaveQueueTests (in TestStack), CanvasTests
ravenhUITests               SmokeTests
scripts/test.mjs            npm run test:ravenh
```

## Decisions

- **No third-party dependencies.** `SQLiteDatabase.swift` wraps the system
  `sqlite3` C API (prepare/bind/step, transactions, `user_version`). GRDB was
  not worth a package dependency for five migrations and a dozen queries.
- **Own database, fresh container.** `Documents/SQLite/hnotes.db`, blobs under
  `Documents/hnotes/<hnote>/<page>/…` mirroring the server object keys, same
  paths as the Capacitor app but in ravenh's own sandbox. Nothing migrates
  from the old app: the first launch hydrates from the server.
- **Schema is a line-by-line port** of `mobile/src/hnotes/store.ts`
  (MIGRATIONS v1–v5: base tables, per-page template, images, `hnotes.layout`
  `'pages'|'infinite'` CHECK + insert-only, `hnote_bookmarks` outbox) plus the
  `SCHEMA_REPAIRS` self-heal from #82 (when `user_version` is ahead but a
  column/table is missing, add it). `StoreTests` run each migration path and
  the repair on a temp file.
- **Sync is a port of `sync.ts`**, same contract (`backend/internal/hnotes`
  handler/service/sync_service.go): hydrate once (`GET /api/hnotes` +
  manifests + blobs), push = dirty blobs first, then one manifest per
  notebook (single-writer ink manifest), explicit bookmark edits as
  `PATCH /api/hnotes/:id` from the revisioned outbox, tombstones for deleted
  pages/images/notebooks, `layout` insert-only and never flipped by the
  server. Sync status (last push, pending count, syncing, last error) lives
  on `AppModel` and shows in Settings. `SyncTests` drive the client against an
  in-process `URLProtocol` mock (`TestStack.swift`) — never a real server.
- **Server URL** in Settings, default `AppConfig.defaultServerUrl` =
  the prod URL from `mobile/vite.config.ts`; launch argument
  `-RAVEN_TEST_API_URL <url>` (or env var) pins it for a run. Under XCTest the
  app never syncs; the UI smoke test additionally pins a closed localhost port.
  `-RAVENH_UI_TEST 1` exposes a "test ink" toolbar button (XCUITest cannot
  draw with the Pencil), `-RAVENH_RESET 1` wipes Documents at launch.
- **Canvas files are drop-in copies.** `HnotePageView.swift` and
  `TwozeroHnoteGroundView.swift` are the #85 versions from
  `mobile/ios/App/App/Hnote/`; change them in one place and copy. The two
  review follow-ups from #85 landed here first: eraser and lasso pans set
  `isInkingInProgress` through `finishGestureInteraction()` so the infinite
  window slide is deferred while they run, and `renderExport` clamps the
  longer side of the preview to 4096 px (`maxExportSide`). `appendStroke`
  registers an undo entry so the test-ink path behaves like a real stroke.
  `#if DEBUG` hooks (`simulateGesture`, `appendTestStroke`, `setLayoutMode`,
  `renderExportForTesting`) exist only for `CanvasTests`. App-specific glue —
  tool picker, undo wiring, image insertion, page switching, save callbacks —
  lives in `CanvasHost.swift` instead of the plugin.
- **Save queue** (`PageSaveQueue.swift`) serialises page saves per page id
  with coalescing, like `saveQueue.ts`; completion bookkeeping happens inside
  the Task so awaiters observe removal (the first version did it outside and
  hung under test). Leaving a notebook, page operations and PDF export
  flush first.
- **Screens** are plain SwiftUI in a `NavigationStack`: list (sort by
  updated/title, context menu bookmark/delete), create sheet (title,
  template blank/grid/dark/grid-dark, "infinite" toggle marked irreversible),
  notebook (canvas, PencilKit tool picker, undo, image insert, page nav for
  paged notebooks, PDF export via share sheet, bookmark), page manager
  (add/move/duplicate/delete/import PDF; infinite notebooks have none),
  settings (server url, sync now, status). No notes features, no web view.
- **Icon** is `desktop/src-tauri/icons/icon.icon` referenced by the project
  as `folder.iconcomposer.icon` and compiled by the asset catalog
  (`ASSETCATALOG_COMPILER_APPICON_NAME=icon`), no copy, no `mac-icon.mjs`.

## Tests — `npm run test:ravenh`

`node mobile/hnotes/scripts/test.mjs [unit|ui|build]`: `xcodebuild
build-for-testing` for the simulator (`RAVEN_SIMULATOR` picks the device,
`RAVENH_DERIVED_DATA` the derived-data dir, default `mobile/hnotes/DerivedData/`,
git-ignored), checks the built bundle (id, display name, icon in `Assets.car`),
then `test-without-building` per bundle.

- `ravenhTests` (28): Store 13 (migrations reach v5 and are idempotent, a v3
  db migrates with rows intact, self-heal of a misshapen v4 db and of a
  missing `hnote_bookmarks` table, a failing step leaves `user_version` at
  the last applied migration, layout insert-only, numbered default titles /
  pinned first / backfill, pages + drawings + cover + tombstones, images
  follow duplicated and moved pages, undo restores deleted media,
  transaction rollback, PDF import appends background pages), Sync 7 (push
  = dirty blobs then one full manifest clearing only what it sent, failed
  push keeps everything dirty, hydrate once with blobs before rows and local
  ids skipped, hydrate rolls back a failed notebook and retries, bookmarks
  pull with offline edits winning and mid-flight edits staying pending,
  `onAppState` hydrates once then pushes, network errors name the url),
  PageSaveQueue 3 (flush waits for the active save and serialises the next
  edit, a failed export stays pending, removed pages cannot start a delayed
  export), Canvas 5 (core/motion self-tests of `HnotePageView` /
  `TwozeroHnoteGroundView`, eraser/lasso deferral, export clamp, tiled PDF
  grid for infinite notebooks).
- `ravenhUITests/SmokeTests` (2): launch empty → create notebook → test ink
  → relaunch → notebook persists; settings shows the pinned server URL and a
  failed sync status (closed port, so no request leaves the machine).

## Phase 2 (not in this PR)

- Remove the Handwritten tab, `HnoteCanvas` plugin and `src/hnotes` from the
  Capacitor app (separate decision, still open). The directory rename landed on
  2026-11-07 as `mobile/` → `mobile/raven/` (owner: "rename it to raven";
  plan `2026-11-07-move-mobile-to-raven.md`) — not `mobile/notes` as written here.
- Auth on the hnotes sync endpoints (both clients).
- Remember the infinite canvas viewport on reopen; double-back during the
  outro pops two levels (both inherited from the Capacitor canvas).
- Device testing on the owner's iPad (phase 1 was verified on the iPhone 17
  Pro simulator only).

## 2026-11-07 — UI matched to the raven app (branch `ravenh-match-raven-ui`)

Owner: "the new ravenh app is supposed to look like the raven app in terms of ui". Phase 1 shipped
with stock iOS chrome (nav bars, Form, List, SF Symbols, system accent). This pass restyles every
screen to the Capacitor app's Handwritten tab / notebook screen without touching behaviour, store,
sync, schema or the canvas files: `ravenh/UI/Theme.swift` (workspace.css + mobile.css tokens, dark-only
like raven, raven's type scale on the system font), `UI/Chrome.swift` (header + back, icon/tool/pill/
chip/row buttons with a no-feedback ButtonStyle, bottom sheet + action sheet, anchored row menu,
sync pill with raven's wording), `UI/Lucide.swift` (raven's Lucide icons drawn from SVG path data).
Screens: list = HnotesTab/HnoteList (files/search/bookmarks places, + new, sort menu, 46pt rows with
bookmark flag + modified date, "ravenh" footer with the sync pill and a settings gear), create sheet =
raven's bottom sheet, notebook = HnoteScreen (48pt header, one scrolling tool row), page manager =
PageManager.svelte (pill buttons, 3-column grid, chip bar), settings = desktop `.knowledge-settings`
language. Evidence: `~/.orca/projects/orch-peg6/tool-outputs/evidence-ravenh-ui/index.md`
(raven via `mobile/e2e/ref-shots.mts`, ravenh via the opt-in `ravenhUITests/ScreenshotTour`, side-by-sides,
light == dark pixel compare). Not reproduced: row swipe-to-reveal, page-manager drag-select, toast errors.
Rebased onto #91 (api token): the token lives in the raven-styled Settings as the desktop's server
section has it — "api token" name/description row with the secure field, a "no token stored on this
device" / "a token is stored on this device" row with clear + save token, a status note — same
accessibility identifiers (`api-token-field`, `api-token-stored`, `save-token-button`,
`clear-token-button`); the footer sync pill says "api token rejected · check settings" on a 401. iOS
blanks secure fields in screenshots, so the token field looks empty in the evidence PNGs by design.
