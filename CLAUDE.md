# raven — agent brief

Self-hosted personal notes platform with exactly three apps (owner 2026-11-28: "there should only be
3 app in this project, two mobile (one notes one hnotes) both the swift version and one tui"):
- **raven native** — the SwiftUI notes app for iOS (`mobile/notes/`),
- **ravenink** — the SwiftUI + Metal handwritten-notes app for iOS (`mobile/ink/`, bundle id `com.twozero.ravenink`),
- **raven-tui** — the terminal app (`tui/`, Bun + TypeScript + OpenTUI).

Amendment (owner 2026-12-09, "lets build this engine from the ground up in swift and metal"; 2026-12-14, "completely replace
the hnotes app with ravenink"): ravenink, the host app of the Swift + Metal ink engine, IS the handwritten-notes app and ravenh
(`mobile/hnotes/`, PencilKit) was deleted from the repo on 2026-12-14. Its server notebooks (`/api/hnotes`) are read once by ravenink's
importer (section "ravenh (deleted …)" below). The three-apps rule stands: notes, handwritten, terminal.

The apps are independent: they share only the Go sync API (`backend/`, with
`docker-compose.dev.yml` for local dev) — no code. Each keeps its own tests and frozen golden
fixtures. Root helper scripts live in `scripts/` (`scripts/tui-golden`: the terminal app's vim golden).
The Svelte + Tauri desktop app, the Svelte + Capacitor iOS app, their Svelte UI, the TypeScript
engines they shared (moved into raven-tui where it uses them, `tui/src/engine`) and the archived
Rust terminal app were deleted on 2026-11-28 (plan `.claude/plans/2026-11-28-three-apps-only.md`;
`git show 0776b08:<path>` has them).
Architecture and every past decision live in `.claude/memory-bank.md`; per-ticket history in
`.claude/plans/` (one file per ticket, YAML frontmatter, read the newest first). Don't paste either here.

## Checkout rules
- **There is no `.env` in this checkout and you must not create one.** Local dev needs no secrets:
  `IS_DEV=true` switches the backend (and raven-tui) to the throwaway `docker-compose.dev.yml`
  stack, and `backend/docker-compose.local.yml` carries local-only credentials for the prod compose
  file.
- **Which server an app talks to**: raven-tui — `RAVEN_API_URL`, then `server_url` in
  `~/.raven/settings.toml`, then `http://localhost:8080` under `IS_DEV=true`, else production
  (`tui/src/net/server.ts`); ravenink — Settings → server address (default production,
  `SyncSettings.productionURL`); raven native — `http://localhost:8080` in Debug builds, production
  in Release (`AppConfig.productionServerUrl`). **Production = the tailnet URL** `https://0x2e82a.tailc92ff8.ts.net:8443`
  (the private door; one constant per app, no key to enter). A saved address that still says the old domain
  (`https://twozero-api.wq0x2e82a.com`, now only the public door) is moved to it once on launch, keeping the sync cursor
  (same server data). Public share links the apps build are `<public domain>/<note id>` (`shareBase`, `AppConfig.shareBaseUrl`);
  notes that still embed `<old domain>/api/files/<id>/content` are resolved by file id against the current server, never rewritten. Every app takes `RAVEN_TEST_API_URL` (env or launch argument) to pin a test run to a
  loopback server; tests never reach production.
- Dependencies: `tui/` installs its own with bun (`bun install --frozen-lockfile`; `check:tui` does
  it). The root `package.json` has none; the Swift apps have no third-party dependencies.
- `AGENTS.md` is a symlink to this file — `make link-agents` (or `npm run link:agents`) repairs it;
  `git ls-files -s AGENTS.md` must show mode `120000`.
- Never commit `.parallels/` (runner state; root `.gitignore` covers it).

## Verification loop (run in this order, all from the repo root)
```bash
npm run check:tui                               # the terminal app (tui/, Bun + TypeScript + OpenTUI): bun install --frozen-lockfile, tsc --noEmit, eslint --max-warnings 0, bun test (unit incl. test/engine, screen snapshots, scripted flows, the pty suite on the app, golden replays, parity tests in test/parity), then test:tui:golden (golden/expected/vim.json must match a fresh run of the real vim; the other golden files are frozen). Bar: all green; a changed snapshot is a failure until reviewed (SNAP_UPDATE=1 rewrites them; review the diff).
npm run test:ravenink                           # macOS + Xcode only: the ink engine (mobile/ink): `swift test` on InkCore (pure Swift, on the Mac), then build ravenink for the simulator and run its UI gesture matrix (pan, fling, pinch, pinch + pan, below-fit spring back, pull to add a page, rotate; each asserts the final camera state and a frame budget). `test:ravenink core` is the fast half. Bar: green; no server exists. Not run by `check:*`; the owner installs each PR's build on his iPad.
npm run test:ravenink:sync                      # optional (Docker + Go + Swift): ravenink's sync client (InkLibrary) against the REAL Go API on a throwaway docker-compose.dev.yml stack (own -p, ephemeral loopback ports, no token, removed afterwards): InkLibraryTests/RealServerTests (6), RealFolderTests (3: folders between two devices, opposite moves at once included, see "ravenink folders") and InkImportTests/RealImportTests (1: hnotes seeded the way ravenh writes them with real PKDrawings, imported through the real server door, compared, pushed to /api/inknotes and pulled by a second device; the hnotes snapshot is byte-identical before and after) on the Mac. Bar: 10 passed; a skip FAILS.
npm run test:ravennotes                         # macOS + Xcode only: build raven native (mobile/notes, the SwiftUI notes app) for the simulator, run its XCTest unit tests (store, sync replayed against its frozen golden files in mobile/notes/golden) and UI tests. Bar: green; no server contacted.
npm run test:ravennotes:sync                    # optional (Docker + Go + Xcode): raven native against the REAL Go API on a throwaway docker-compose.dev.yml stack (own -p, ephemeral loopback ports, no token: the tailnet is the access control, removed afterwards): ravenNotesUITests/RealApiTests on the simulator. Bar: 1 passed; a skip FAILS.
npm run test:tui:perf                           # optional: builds the compiled binary (bun build --compile) and prints the terminal app's figures next to their budgets (keystroke, frame, launch, typing frames, binary size, memory, idle CPU, graph step / settle, index, search); plan 2026-11-19-raven-tui-bun-opentui §5.2 has them next to the Rust app's.
npm run test:tui:sync                           # optional (Docker + Go): the terminal app's sync against the real Go API on a throwaway docker-compose.dev.yml stack (own -p, ephemeral loopback ports, removed afterwards). Bar: 5 round trips between two terminal devices (the second is test/kit/secondClient.ts) + 1 on the real binary.
(cd backend && go vet ./... && go test ./...)   # Bar: vet clean. (files, hnotes, inknotes, notes, server, share, shared and sync have tests; every other package prints "no test files".)
```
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

## Running the apps
- raven-tui: `make tui` (the dev stack, `IS_DEV=true`), or the installed `raven-tui`
  (`make install-tui`). Agents drive it headlessly through its tests (`tui/test/kit`: the harness,
  the pty session on the real binary); see "Terminal app" below.
- ravenink / raven native: open the Xcode project, ⌘R on a simulator or device; agents use the test
  scripts (`npm run test:ravenink`, `npm run test:ravennotes`), which build Debug for the simulator and
  never contact a server.
- The API: `make dev` (= `make dev-backend`: the dev stack + `go run` with `IS_DEV=true`).

## Invariants (break these and review/build fails)
- The three product apps share no code (ravenink, the engine's test app, shares none with them either). What keeps them compatible is the server's API and the on-device
  formats each app owns; a change to the wire format is a backend change every client follows.
- Notes are local-first in every app: UI code never calls the HTTP API for notes; it writes the
  local SQLite store and the sync engine pushes.
- Backend: `updated_at` is set by DB trigger only; every list query filters `deleted_at IS NULL`;
  migrations are `.up.sql`/`.down.sql` pairs under `backend/internal/shared/migrations/` and run
  from `twozero-api` only.
- **Two doors, one process** (owner 2026-12-20, plan: tailnet-private API; `backend/internal/server`, `cmd/api/main.go`).
  The **public door** (`PUBLIC_ADDR`, container :8080, what the Dokploy domain reaches) serves only `GET /<note id>`
  (the share page: only `is_public` and not deleted, otherwise the same 404 for private, deleted and missing),
  `301 /share/note/<id>` → `/<id>`, `/share/graph[/<id>]`, `/health` and `GET /files/<uuid>/content|thumbnail` for a file a
  public note references (`files.Service.Public*`); every `/api/*` path is **404, not 401**. Share pages point their images at
  that `/files/…` path (`share.PublicFilesPath`), never at `/api`. The **private door** (`PRIVATE_ADDR`, container :8081) is
  the full API as before (plus the public routes). The compose files publish it on `127.0.0.1:${BACKEND_PRIVATE_PORT}` only; the host
  runs `sudo tailscale serve --bg --https <port> http://127.0.0.1:<port>` (docs/deployment.md), so who may reach it is the tailnet
  ACL — no Tailscale sidecar, no auth key, nothing in the app talks to Tailscale. `PRIVATE_ADDR` unset = one listener
  (everything on `PUBLIC_ADDR`/`PORT`, what `make dev` and the sync scripts use): only with `IS_DEV=true`, otherwise the process exits, because nothing but the door guards the API. `API_PUBLIC_BASE_URL` = the public domain
  (share links); `API_PRIVATE_BASE_URL` = the tailnet URL embedded in file/hnote/sync URLs (empty = the public one).
  A new route is private by default: add it to the public door only on purpose (and with a test in `internal/server`).
- **No API auth, no token** (owner 2026-12-20: "as long as youre connected to the tailnet you can access it with no key, no auth"). Who may reach
  the private door is the tailnet ACL and nothing else; every `/api/*` route answers anyone who gets there. `RAVEN_API_TOKEN`, `RequireAPIToken`
  (`internal/shared/auth.go`) and `KEEP_PUBLIC_API` were removed once the three apps moved to the tailnet URL (deploy order in docs/deployment.md);
  an `Authorization` header a client still sends is ignored. The apps keep no token: raven-tui ignores a leftover `api_token` in settings.toml,
  ravenink and raven native delete their old Keychain item (`LegacyApiToken.purge()`) when they start. An unreachable server reads
  "can't reach server — on tailscale?" in each app's sync status. Do not add a key, a login or a per-route guard back without the owner.
- **No external connections** (owner 2026-12-16: "there should be no external connections at all"): neither the server
  nor any of the three apps calls a third-party service, except where the owner says otherwise (the owner's own
  server — the Go API and its MinIO / Postgres — is not a third party). No OAuth, no account linking, no API
  keys for someone else's service, no remote lookups (titles, previews, fonts, CDNs, analytics). The Google
  connection (removed 2026-12-16, #166, migration 0021) and the Linear connection (removed 2026-12-16, migration
  0022: `internal/connections`, `/api/connections`, `ENCRYPTION_KEY` and the AES-256-GCM cipher, raven-tui's Linear title
  lookup) are gone; pasted Linear / Notion / Slack / GitHub URLs are still recognised and labelled locally
  (`tui/src/core/app-links.ts`, string parsing only, no request). Expand/contract: migration 0022 deleted every
  `connections` row but KEPT the table and its columns (`refresh_token`, `token_expires_at` left by 0021, `workspace`,
  `account_id`, the Linear unique index) because the previous binary still lists, deletes and upserts in it while
  blue/green runs both; a later migration drops the `connections` table (and with it those columns) once no
  pre-0022 binary runs. Do not edit 0016 / 0021 / 0022. The previous binary also still requires `ENCRYPTION_KEY`
  in its env (the current one ignores it), so keep it set in Dokploy until that old binary is gone.
  Known third-party calls NOT yet decided by the owner (listed, not removed): raven-tui's OpenAI refine; see the PR report.
  **Exception (owner 2027-01-02)**: ravenink's "ask" sends the lassoed picture and the question (and the earlier turns of that conversation) to the owner's own orca agent
  over the tailnet (`docs/orca-draw-contract.md`), and orca passes them to its model provider; the agent reads other pages of the notebook itself, over MCP at raven's backend. Nothing else leaves the device, and the address is the owner's own.

## ravenh (deleted 2026-12-14) and the import into ravenink
- ravenh (`mobile/hnotes/`, SwiftUI + PencilKit, bundle id `com.twozero.ravenh`) was replaced by ravenink (owner 2026-12-14: "completely replace the hnotes
  app with ravenink", plan `.claude/plans/2026-12-14-ravenink-replaces-ravenh.md`). Its code, tests and its long canvas notes are in history:
  `git show 429d8e0c:mobile/hnotes/<path>` (the last commit that has it) and the plans `2026-11-06-ravenh-app`, `2026-11-17-ravenh-goodnotes-feel`.
- The server's `/api/hnotes` routes, the `hnotes` tables and `backend/internal/hnotes` STAY for now: they are the import's read-only source (and raven-tui's fallback).
  Removing them (a migration dropping the tables) is a later PR, after the owner has confirmed the import on his iPad.
- **The importer** (`mobile/ink/Sources/InkImport`, layers: `HnoteSource` (read-only: `ServerHnoteSource` = plain GETs) → `DrawingDecoder` (`PencilKitDrawingDecoder`, the only file
  that imports PencilKit) → `StrokeConverter` (control points → the exact quadratic B-spline in page units, width from `ImportCalibration.drawnDiameter` measured against `PKDrawing.image`,
  marker = 35 % alpha, partial-eraser stretches = separate strokes) → `HnoteConverter` (pages, `PageFitter`: a page grows or, for an infinite canvas, becomes ONE page of the content's size
  with a custom paper at Letter pitch, tiled past 16 000 units; pictures from the fractions of the page; a ravenh PDF/image background = its 150-dpi PNG composed aspect-fit on white and made a
  one-page PDF asset by `ImagePagePDF`) → `NotebookAssembler` (staging directory, read back and counted) → `HnoteImporter` (adopts into the library; the notebook id IS the hnote id, so a rerun
  never duplicates; `ImportLedger` = `<library>/hnote-import.json`; an hnote changed on the server since is not overwritten ("import again as a copy"); a notebook removed since is not brought back;
  observer `HnoteImportObserver` for progress). The natural width of a notebook (the iPad's short side − 32; the file does not record it) is read from the first page preview PNG (width / 2),
  else the importing iPad's, else 788. App: Settings → "Import from ravenh" (`ImportModel`), a hint on the empty library; `-RAVENINK_FAKE_HNOTES 1` runs it on three generated notebooks.
  Trashed hnotes are not on the server's read routes and are not imported (the app says so).
- **Deploy order** (nothing is deployed by an agent; the owner's go-ahead only): (1) in ravenh confirm nothing is pending to sync and restore any trashed notebook he wants; (2) merge the stack and deploy the
  backend with migration 0020 (`/api/inknotes`; check `GET /api/inknotes/sync/snapshot` on the tailnet URL → 200); (3) install ravenink beside ravenh (its server is already the tailnet URL); (4) Settings → Import
  from ravenh, read the summary, open a few notebooks, let it sync (the notebooks and their covers go up to `/api/inknotes`; raven-tui then lists them); (5) keep ravenh and the hnotes tables for a while;
  (6) only after he confirms on the iPad: delete ravenh from the iPad and remove `backend/internal/hnotes` + its tables in a later PR.
- raven-tui lists the handwritten notes from `/api/inknotes/sync/snapshot` (cover preview, view only) plus the hnotes not imported yet, and only hnotes while the server answers 404 for inknotes
  (`tui/src/net/handwritten.ts`).

## raven native (native SwiftUI notes, `mobile/notes/`)
- The notes app in SwiftUI (owner request 2026-11-21, reversing "notes stay Svelte"; plan
  `.claude/plans/2026-11-21-raven-notes-swift.md`, built in phases). It replaced the Capacitor notes app (deleted 2026-11-28) and lives next to
  ravenink: own bundle id `com.twozero.raven.native`,
  display name "raven", own container, nothing migrates (the server hydrates
  it). Open `mobile/notes/ravenNotes.xcodeproj`, scheme `ravenNotes` (iOS 17+, iPhone + iPad). No
  third-party dependencies, no web view. The project uses file-system-synchronized groups: a new
  `.swift` file under `ravenNotes/`, `ravenNotesTests/` or `ravenNotesUITests/` is in its target
  without touching the pbxproj. App icon: `mobile/icon.icon` (shared with ravenink, `path = ../icon.icon`).
- **A Debug build never talks to production on its own**: `AppConfig.defaultServerUrl` is
  `http://localhost:8080` under `DEBUG` and the production URL in Release; the server is editable
  in the settings sheet (changing it drops the pull cursor). `-RAVEN_TEST_API_URL <url>` (launch
  argument or env) pins it for a run; `-RAVEN_RESET 1` wipes Documents/, settings and the stored
  token; inside the XCTest host (`AppConfig.isUnitTestHost`) the app model never starts a sync.
- Layout: `ravenNotes/Store` (`SQLiteDatabase` raw sqlite3; `NotesSchema` + `Titles` = ports of
  the former TypeScript notes engine's `schema.ts` / `titles.ts`, same tables and `user_version`, file
  `Documents/SQLite/twozero.db`; `NotesRepo` = `repo.ts`; `BlobStore` / `FileBlobStore` = the blob
  cache under `Documents/files/{id}/…`), `ravenNotes/Sync` (`SyncEngine`, an actor = `sync/push.ts`
  + `pull.ts` + `scheduler.ts`, statement for statement; `SyncStatusStore` = `statusStore.ts`;
  `ApiClient` behind the `ApiTransport` protocol = `apiFetch.ts`; `LegacyApiToken` deletes the old Keychain token at launch;
  `Wire` = `sync/wire.ts`), `ravenNotes/Engine` (framework-free ports: `EngineClock` = `nowISO`),
  `ravenNotes/App` (`AppModel`: the one state object, every write goes repo → `changed()` → debounced
  push; `AppConfig`), `ravenNotes/Screens` (`Root` = first run, then `Shell`; `Shell/EditorShell` = the one screen, direction D "editor first" (owner 2026-12-19): the open note fills it and the library (`Library`, slides over from the left, edge drag; pinned group, sort, trash with restore), the command palette (`Palette`: ⌘K, notes + commands from `CommandCatalog`), settings and a toast with undo are layers over it; `ShellModel` = open note, back history and every command; no navigation stack), `NotesList` = `NotesListModel` (order, groups), `Note` (editor + `FormatPill`), `Settings`, `ravenNotes/UI` (`Theme` = ravenink's Mono tokens (black, white, greys; `mobile/ink/ravenink/Theme/Mono.swift`), never hex in a screen; `Mono` = round buttons, pills, toast; `Chrome` = header, buttons, the
  bottom sheet / action sheet / anchored menu with no press highlight, the sync pill; `Lucide`).
  The UI kit started as a copy of the deleted ravenh's `UI/` and is this app's own.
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
  cache and are fetched through `BlobStore`. `Screens/File` is the
  attachment screen (image, PDFKit, video, rename); the list's attachments section is
  `AttachmentCatalog.svelte`. Known gaps next to the phone app: tables, math, callouts and note
  embeds show as source; a picture shows as source while the caret is on its line.
- **Golden fixtures are frozen and the app's own** (`mobile/notes/golden`, 2026-11-28): they were
  generated from the TypeScript notes engine the deleted apps ran, before it was removed. `cases/sync.json`
  (starting rows, local writes, sync runs with the server's replies, `during` = an edit landing
  mid-request) + `expected/sync.json`: `ravenNotesTests/SyncGoldenTests` replays the cases and
  requires the same requests (order and bodies), rows, cursor, cached blobs and status;
  `attachments.json`, `knowledge.json`, `rename.json`, `schema.json`, `titles.json` hold the
  attachment helpers, the note index, schema and default titles. Nothing regenerates them; a
  deliberate behaviour change edits the fixture with the Swift change. The app reads nothing outside
  `mobile/notes` (the icon aside).
- **Delete forever (notes)**: a note provably never sent (`base_updated_at` NULL and no row in `note_push_attempts`, schema v6: every push
  marks its notes BEFORE the manifest request (after the blob uploads), so a lost answer still counts as sent) is hard-deleted at once. One the
  server knows or may know gets the local-only column `purge_pending` (schema v5): hidden from lists, trash, search and links, still
  `dirty` so the next push sends `is_deleted = 1`; the confirmed row stays as a hidden tombstone (`dirty = 0`) so a pull
  whose cursor is still behind the delete cannot put it back in the trash, and the pull that advances the cursor deletes
  it (`SyncEngine.doPull`). A newer edit from another device still wins and cancels the purge. A note deleted forever
  while its first push is in flight (the row went at once, the server got it anyway) is put back as such a tombstone
  when that push answers (`SyncEngine.inFlightPurgeTombstone`). Attachments have no
  delete-forever (soft delete only), so nothing to purge there. Tests: `DeleteForeverTests` (not golden: the TypeScript
  engine hard-deleted at once).
- Any new HTTP call must go through `ApiTransport` / `BlobStore` so tests can script it; UI code never calls the API for notes.
- Checks: `npm run test:ravennotes` (= `node mobile/notes/scripts/test.mjs`; `unit`, `ui` or `build`
  as an argument; `RAVEN_SIMULATOR`, `RAVEN_TEST_VERBOSE=1`, `RAVEN_IOS_VIDEO`). Unit tests use
  scripted transports (`ScriptedServer`) or an in-process URLProtocol (`MockServer`); UI tests pin
  `RAVEN_TEST_API_URL` to loopback. `mobile/notes/scripts/fake-api.mjs` is an in-memory stand-in
  for the sync routes on loopback (with `/__seed`, `/__state`, `/__config` test controls) for UI
  tests and for looking at the app with data (`scripts/demo-seed.json`). `npm run
  test:ravennotes:sync` (`scripts/sync-roundtrip.mjs`) is the one check against the real Go API
  (`ravenNotesUITests/RealApiTests`, which `test:ravennotes` leaves out). Do not edit Swift sources
  while a test run is still building: the run then tests a half-edited tree.

## Ink engine and ravenink (Swift + Metal, `mobile/ink/`)
- Plan `.claude/plans/2026-12-09-ink-engine.md` (layers, patterns, the PR stack with budgets). One PR per
  owner step; each is installed on his iPad as the app **ravenink** (`com.twozero.ravenink`, icon
  `mobile/icon.icon`, iOS 17+, iPad and iPhone, no dependency on ravenh; the engine uses no PencilKit, only the importer's decoder does).
- `mobile/ink/Package.swift` = package `InkEngine`, one-way dependencies `InkCore` <- `InkRender` <- `InkUI` <- app.
  `InkCore`: pure Swift (Foundation + simd, no UIKit/Metal): document and page model, layout, camera,
  limits, the `MovementDriver` seam with its physics (`MovementController`) and `PullToAdd`, strokes
  (`Stroke`, `StrokeStore`, `StrokeEdit`, `StrokeEditComposer` (a gesture's frame edits folded into one undo edit per page), `SpatialGrid`, `StrokeGeometry`), the notebook file (`NotebookArchive`, v2), sample
  content, frame statistics, and (step 3) the pen: `Pen/` (`StrokeBuilder`, `PressureCurve` + decorators, `TipTaper`,
  `PenConfiguration`, `SliderScale`, `CameraHistory`), `Tools/` (`Tool`, `ToolID`, `ToolController`, `PenTool`, `EraserTool`, `LassoTool`, `CommandStack`,
  `EraseCommand`, `StrokeEditCommand` + `TransformCommand` / `DeleteCommand` / `PasteCommand` / `CompositeCommand`, `TouchArbiter`, `PenPathStatistics`, `LatencyPolicy`), (step 5) the lasso: `Items/` (`PageItemSet` / `ClipItem` /
  `PageItemHandler` + `PageItemRegistry` = the abstraction of things on a page, `StrokeSet`, `Similarity2D`, `LassoMask`, `StrokeSelector`, `Selection` + `SelectionState` (what the renderer, menu and HUD observe), `SelectionGeometry` +
  `SelectionGesture`, `SelectionController`, `ClipboardArchive` + `ClipboardStore`, `PageContent`), (step 7) `PDF/` (`PDFPageRef`, `PDFPageSizing`, `PDFTileScheme`, `PDFTileKey`, `PDFTilePlanner`, `InsertPagesCommand`), (step 6) `Images/` (`ImageItem`, `ImageStore`, `ImageEdit`, `ImageSet`, `ImageClip`, `ImageItemHandler`, `ImagePlacement`, `AssetStore`), (step 4) the eraser: `Eraser/` (`EraserCutter`,
  `EraserConfiguration`, `ToolCursor`, `EraserStatistics`), `NotebookPackage` + `Autosaver`; `swift test` runs `Tests/InkCoreTests` on the Mac, and `Tests/InkRenderTests` renders every
  template offscreen with the Mac's GPU against a CPU reference.
  `InkAsk` (pure Swift + Foundation, InkCore only; owner 2027-01-02; contract v3 `docs/orca-draw-contract.md`): the lasso's "ask" below the UI; the answer is drawn on a card of its own, never on the page. ONE request, ONE streamed response in the shape of an OpenAI chat completion:
  `AskClient` (`@MainActor`, one ask: POST `<base>/v1/chat/completions` through `AskTransport` (`URLSessionAskTransport`, a scripted one in tests), server-sent events read as bytes arrive (`AnswerStream`), the text read as lines,
  one op per line (`OpLineReader`); no resume, no ids, no results route: closing the connection is cancelling, a broken or 30 s silent connection before `[DONE]` is `dropped` and keeps what was drawn), `AskRequest` (the chat:
  earlier turns as text, the newest with the picture, and `raven` = conversation, notebook id, page id + paper, selection box, the card (`width`, `usedHeight`), pen; `AskConversation` keeps the turns), every picture under 2000 px and 3.7 MB with
  `AskPicture.fit`, wire types tolerant of anything (`JSONValue`, `AskOp`), `OpInterpreter` (op → paths: stroke line arrow rect ellipse diamond curve text graph highlight; validates, slides a slightly-off frame back, clips;
  a colour is moved into a range that reads on the page's paper (`Legibility`); a stroke keeps its corners; a highlight is ONE segment; `MathExpression` + `GraphPlotter`, `StrokeFont` = bundled single-line EMS Tech (OFL; notices
  in `StrokeFontLicenses`, shown in Settings) behind `GlyphFont`, `TextLayout`), `DraftDrawing` (the answer's strokes held apart from the notebook, in card coordinates on the card's one-page `AskNotebook` (360 units wide),
  observers per op, `undo` ops, `clear()`; never touches the owner's page), `DraftPlayback` (draws the draft at pen speed, a growing stroke as a live stroke, injected
  `PlaybackClock`, `finishNow()`), `AskCardRecord` (a card as plain values: id, page, anchor rect, origin + scale, collapsed, questions, answers as op lines: what the next change saves, see the PR notes), `AskCardPlacer` (right of the area, else left, else below), `AskCardConnector`, `AskAnswerReplay` (an answer received earlier, drawn again). `mobile/ink/scripts/fake-orca.ts` (Bun, 127.0.0.1 only, hard lifetime; random cuts of the bytes and of the text; scripts chosen by `[name]` in the
  question: draw slow burst drop error late undo garbage long essay replay, `[rejectNNN]`, `[thinkMS]` waits first; `[replay] dfs|dfs-more|circuit|crowded` plays a real answer from `scripts/replays`; `/_debug/latest` says what the last request carried) is the server double for tests (`FakeOrcaTests` runs the client over a real URLSession against it when
  bun exists) and for the UI tests (`mobile/ink/scripts/test-ask-ui.sh`).
  The UI: `AskSession` (one card's state machine: composing → working → drawing → answered/failed, close, follow-ups in one conversation, Ask again; `AskDraftHost` and `AskRequestSource` come in as protocols, so it runs on the Mac),
  `AskProblem` (the words), `SelectionPicturePlan`, `AreaMark`;
  `InkUI/Ask` has `AskController` (one per open notebook: the cards, the one bar's target, the mark on the page, the lines; `close()` on leaving), `AskCard` (values + session + drafts), `AskCardView` (header to drag, collapse, delete, corner resize, a circle when
  collapsed; its own `NotebookRenderer.inkRenderer` over the card's own `StrokeStore`; a subview of the notebook's view above the page, so its touches never reach the page's recognizers), `AskCardDrafts` + `AskDraftDisplay`, `AskCardDeletion` (ONE undo step),
  `AskRequestBuilder`; `InkLibrary.AskSettings` (address, empty by default;
  `-RAVENINK_FAKE_ORCA` loopback only); the app has `AskBarModel` + `AskBar`.
  Ask contact sheets: `InkRenderTests/AskContactSheetTests` renders every op and the whole font through the real renderer into `$ORCA_ARTIFACTS`.
  `InkRender`: Metal (shaders are Swift strings compiled at start-up: paper and ink), page layers behind
  `PageLayerRenderer` (factory `PageLayerFactory`; decorators for ruling, shadow, the image layer and the stroke layer),
  per-page GPU stroke buffers, `LiftedLayer` per kind, `ImageTextureCache`, `ImageDecoder` / `ImageImporter`, (step 7) `PDFRenderResources` / `PDFLayerDecorator` / `PDFTextureCache` / `CGPDFPageRasterizer` / `PDFImporter` / `GeneratedPDF`. `InkUI` (compiled only where UIKit exists): `RenderCoordinator` (display
  link, needs-render flag, frame statistics), `NotebookViewController` (wiring only: `IdleWork` + its `IdleTask`s, `PencilInteractionAdapter`), `SelectionMenuController` (the menu, the share sheet, the picture of a selection) + `SelectionMenuView`, `ImageInsertionController`, `SystemClipboard`, the Metal-backed view,
  the finger recognizer, the Pencil recognizer + `StylusInputQueue`, the pull-to-add hint, the debug HUD, the test
  readout. `mobile/ink/ravenink` = the app (PR 8, plan §24; design G "Mono", black and white): `App/` (`AppEnvironment`, `AppModel` = observer of the library, the tabs and the sync,
  `NotebookScreenModel`, `PreviewService` = covers and thumbnails), `Screens/` (Library + the scan inbox, Notebook = header + tab row + tool row + the engine's view, the page overview, Settings; plan §26), `Theme/`;
  `ravenink.xcodeproj` (synchronized folders; the package is a local reference). PR 9 adds: library sort (`LibrarySort`: modified / created / title, bookmarked first, `ravenink.sort`), "Go to content" in the notebook menu (`ContentFraming`, `NotebookViewController.jumpToContent`; an imported infinite canvas opens on its content: `NotebookRecord.landsOnContent`), the cover upload (`SyncEngine` PUTs `blobs/cover` from `PreviewService.currentCoverPNG`, row `hasCover`) so raven-tui can preview a notebook, and the importer `InkImport` (section "ravenh (deleted …)" above).
  `InkLibrary` (pure Swift, `swift test`): `NotebookLibrary` (index.json + one `NotebookPackage` per notebook under `Documents/ink-library`), `LegacyMigration` (the old single notebook moves in once),
  `OpenTabs`, `SyncSettings`, `InkApi` (the ONLY code that knows a URL), `SyncEngine` (pull, then push; notebook-level last-writer-wins,
  the loser kept as a "(conflict copy)"), `SyncCoordinator`. Server side: `backend/internal/inknotes` (migration 0020, table `ink_notebooks`, `/api/inknotes/…`; never the hnotes tables, ravenh reads those).
  **ravenink folders** (owner 2026-12-20; plan `2026-12-20-ink-folders`, contract `docs/ink-folders.md`): migration 0023 (expand-only: table `ink_folders`, `ink_notebooks.folder_id`, one revision sequence shared with the notebooks so a pull is one cursor), folders travel in the SAME `/api/inknotes/sync/push|pull|snapshot` (`folders`, `deletedFolders`, `folderResults`, a notebook's `folderId`: absent in a push = leave alone, null = the top); the server never walks the tree on a read (the device builds it from the flat list), enforces parent exists / no cycle / depth 32 / sibling names unique (a second one gets " 2") / name 1-200 on write, a delete moves the contents up (or deletes them with `deleteContents`) in one transaction, pushing the same folder again is a no-op, ids are the client's. ravenink: `FolderRecord`, `NotebookLibrary+Folders`, `SyncEngine` (folders before notebooks, a move downloads nothing), the library screen (folder tiles, breadcrumb, new / rename / move / delete, search across all folders), `-RAVENINK_SEED_FOLDERS`. raven-tui lists a notebook as `folder / sub / title`. An older build ignores the new fields and its pushes leave a notebook's folder alone.
  Scanning (plan §25): `ScanSource` (InkCore) with `DocumentCameraSource` (VisionKit) / `GeneratedScanSource` (`-RAVENINK_FAKE_SCANS`), `ScanStore` (InkLibrary, the "scanned pages" pool, device-only), `ScanPDFBuilder` (scans become ONE PDF imported through the PDF path: no new page kind, no format change, syncs as an asset).
  Moving pages (plan §27): the overview's Move sends pages to ANOTHER notebook: `MovePagesToNotebookCommand` + `PageTransferDestination` (InkCore), `NotebookPageDestination` (InkLibrary: writes the target's package, copies assets by hash, marks it dirty); undo takes them out of the target again. The image tool's photos live in the tool row's sizes/colours area (no row of their own).
  Image pages (plan §28): the new-page menu's Image makes a page whose background is the picture, through the PDF/scan page path (`ImagePagePDF`: a hand-written one-page PDF around a 2200 px JPEG, so the same picture is the same asset).
  A test run (`-RAVENINK_UI_TEST`) starts in one scratch notebook (`-RAVENINK_LIBRARY 1`: in a throwaway library) and has no server unless `RAVEN_TEST_API_URL` (loopback) is given.
- The page opens at ravenh's fit: **0.65 of the viewport's width**, centred (`PageFit`, `LayoutMetrics.fitWidthFraction`;
  542 pt of an 834 pt iPad, 776 pt of 1194), Letter pages (612 x 792, ravenh's 8.5 : 11), min zoom = the fit, max
  zoom absolute = step 1's (viewport / 99.2 page units, `CameraLimits.narrowestVisibleWidth`, about 9.5 x the fit).
  Page templates are ravenh's strings (`PageTemplate(string:)`: blank, grid, lined,
  dark, grid-dark, lined-dark; empty/unknown = blank; fills white / #2b2b2b, ruling black 16 % / white 17 %), one
  per page (`Page.background`, a `PageBackground` kind: a template, a custom paper, or (step 7) a PDF page), drawn by the page
  layer's analytic ruling with the pitch (page width / 37.4) and line width (2/1688 of it) in PAGE units, exact
  box-filter coverage, a 0.5 pt floor, fading out below 9 device px per cell. The picker (top left in step 1, bottom left from step 3 on, where the pen toolbar is top left; ravenh's four: blank/grid x light/dark, lined drawn but not offered) sets the page
  in the middle of the screen and the template of pages added next (`Document.newPageTemplate`, pull to add);
  the app default (`ravenink.newPageTemplate`, UserDefaults) seeds NEW notebooks only; a notebook file (`NotebookArchive`
  v2) stores every page's template string and the new-page template, and a v1 file's pages whose paper is a template's
  come back as that template (any other paper stays custom) and its new-page template is left alone. The ground behind
  pages is #222224 whatever the template. Plan section 9 has the numbers.
- The coordinate rule: all model data is in page units; zoom and pan live only in `Camera` (centre in
  notebook space + zoom), applied at draw time and never baked into data. Never write a screen-point
  value into the model; never rebuild content because the zoom changed.
- Movement is our own physics (not UIScrollView): one recognizer reports the fingers (direct touches only,
  so a Pencil never moves the page), `MovementController` anchors the page point under the fingers, adds iOS's
  rubber band and deceleration constants, springs back; it is deterministic in time, so tests replay gestures.
  Feel is `MovementTuning` (`Physics.swift`, every constant and its measured duration in one place): band slope
  0.40 and travel 0.30 of the viewport, springs critically damped at w = 30 (about 0.25-0.3 s to a pixel), glide w = 26,
  pull to add at 200 pt of finger (`MovementTuning.pullFingerDistance`, about 65 pt shown) held 120 ms; a pinch clamps the zoom-driven centre hard, so nothing
  slides after the fact. Plan section 9a.
  Which touch moves the page, draws, or is a palm is decided in one place, `TouchArbiter` (palm radius, grace after the
  Pencil, "draw with Pencil only" default on); both recognizers ask it. The Pencil has its own recognizer
  (`StylusGestureRecognizer`: every coalesced sample, predicted samples, force with late updates, altitude, azimuth),
  which reports to a `StylusInputSink`; `ToolController` forwards to the selected `Tool` (the pen; the eraser and the
  lasso plug in there and never touch the input path). Samples are consumed at the start of the display link's tick
  (`RenderCoordinator.onFrameStart`), mapped to page units through the camera of each sample's time
  (`CameraHistory`), never main-thread work beyond the builder; `LatencyPolicy` switches the cheap latency wins.
- Redraw is on demand: the CADisplayLink sleeps unless the camera, the document or the stroke store changed
  or physics is running (`RenderCoordinator` owns that; the view controller does not). Do not add a continuous
  render loop; "nothing is drawn while idle" is a requirement.
- Ink (step 2): strokes are chains of quadratic segments whose nodes carry (x, y, radius) in page units, held in
  `StrokeStore` keyed by `PageID` (never inside `Page`), drawn one instanced quad per segment with the distance
  computed in the fragment shader (no textures, no tiles, no cache: ink and paper go through the same
  uniforms in the same pass, so they cannot disagree during a movement). Do not add a raster cache or a
  zoom-dependent rebuild. A page's GPU buffers are built when it is drawn or just before (never for the whole
  notebook), appended at the tail, replaced (never overwritten) otherwise. `StrokeGeometry` is the Double
  reference of the shader maths and the hit-test of later steps (`touches(_:disc:reach:)` inflates by the tool
  radius: the distance far from the edge is an upper bound); change both together. A stroke is composited as the
  EXACT union of its segments: a second colour attachment (R32Uint, framebuffer fetch, memoryless on a device;
  `MetalContext.makePass` makes every pass with it) holds per pixel the stroke's token and its largest coverage so
  far, and a segment writes only the alpha that raises it (any opacity works, so translucent ink needs no
  change); every pipeline declares the attachment, only ink writes it. The stroke being drawn is NOT in the page's
  buffers: `StrokeStore.live` is drawn from a ring of small buffers (`LiveStrokeBuffer`) with the same pipeline and
  instances, and pen-up folds it in with `commitLive` before the next frame (no pixel changes). The notebook file
  is versioned: generation 1 (`NotebookArchive`, one file) is still read, generation 2 (`NotebookPackage`, a
  directory: manifest + a checksummed file per page, atomic writes; version 3 keeps every page's template and the new-page
  template in the manifest, older packages read with their papers recognised as templates and no new-page template, so the
  launch default applies) is what the app keeps (`Documents/notebook.inkbook`,
  opened lazily page by page: `StrokeStore.attach`, `ensureLoaded` before any read or write of a page, `prefetch`
  ahead of the view; `Autosaver` saves dirty pages off the main thread). Add fields at the end of a page chunk or bump the
  version, never reuse. The stroke builder (`StrokeBuilder`) is deterministic and incremental; its constants are
  named in the file and stated in the plan (§6 step 3). Pen thickness is in page units, never times the zoom.
- Edits and the eraser (step 4; plan §13). Every change of a page's stroke list is a `StrokeEdit` (changes ascending, non-overlapping,
  indices of the list before it; `inverse` gives the undo): `StrokeStore.splice` (a stroke replaced by its pieces in its z place),
  `insert(at:)`, `remove`, `replace`, `transform`, `apply(edit)` for undo and redo. `PageStrokes` keeps a z key per stroke (no position
  table to renumber), a grid keyed by stroke updated in place, and a journal of the edits applied; the GPU mirror
  (`PageStrokeBuffers`) replays the journal at the start of the frame that draws the page (atomic: a frame shows the page before an edit or
  after it): new strokes are written at the tail of the instance buffer, removed ones are dead (drawn by nothing) until idle compaction, and an
  edited page draws through a z-ordered index list. Never rewrite an instance in place and never add a code path that rebuilds a page for an
  edit (`rebuilds` in the readout and HUD must not move while erasing). The eraser (`EraserTool`, a `Tool`; touch arbitration unchanged)
  erases at touch-down and along the capsule between coalesced samples, never with predicted samples; its size is a diameter in PAGE units,
  never times the zoom; `EraserCutter` cuts strokes by de Casteljau (same curve, same radius profile, round caps tangent to the eraser) or, in
  stroke mode, removes touched strokes; `ToolCursor` holds the ring (page units, drawn by `CursorRingRenderer` through the camera); a
  gesture is one `EraseCommand`. Do not scan a page to find strokes: ask the grid.
- The lasso (step 5; plan §15). `LassoTool` (a `Tool`; the arbiter asks `claimsTouch` so one finger on the selection moves it even in pencil-only mode) draws a loop in page units (`ToolCursor.loop`),
  A selection always puts the lasso in hand (`ToolController.keepLassoInHand`, wired in `NotebookViewController.init`): a paste or duplicate makes a selection while the pen may be in hand (every notebook tab opens on the pen), and without the lasso the next drag drew, erased or moved the page (fixed 2026-12-26, tests `PasteThenDragTests`, `PasteDragTests`).
  selects strokes with at least half their length inside (`StrokeSelector`, non-zero winding bitmap `LassoMask`), or one stroke by a tap, and grabs the box and handles (`SelectionGeometry`: corner = uniform resize about the opposite
  corner, the handle above = rotate, body = move; one `Similarity2D`, radii scale with it). **Nothing is committed per frame**: lifting hides the selected ids from their page's draw list (`PageStrokeBuffers.setHidden`) and the
  each kind's `LiftedLayer` (registered with the renderer, prepared at idle; the strokes' own instance buffer) draws them through the kind's pipeline with the ONE `PageUniforms.transform`; the drop is ONE edit and one `TransformCommand`, committed by `SelectionController.flush` right after
  the frame that shows the last position (every entry point flushes first), strokes on top of the target page (the page under the selection's middle). Never put a per-frame store edit, a page rebuild or a layer rebuild into a drag.
  Selection, hit-testing, transform, clipboard and screenshot work on `PageItemSet` / `ClipItem` (an image is another kind: a handler, a set, a clip item and a layer), never on strokes directly; every item API takes a `PageContent` (the strokes and the images), never a store. Clipboard: the engine's archive
  ("RCLP", versioned) on the system pasteboard plus a PNG; screenshot: `NotebookRenderer.renderRegion` at 3 px a unit to the share sheet, no Photos permission. The draw list of an edited page is persistent and patched in place
  (`PageStrokeBuffers.order`, tested against a fresh build); pieces of one stroke share its union group (`Stroke.group`, in the file); a finger's first erase is held for 3 points or 0.15 s.
- Images (step 6; plan §18). An `ImageItem` is a property of a PAGE (`ImageStore`, keyed by `PageID`, z = list order, newest on top; images are always under the page's ink): a file's `AssetID` (SHA-256), its pixel size (the aspect never changes) and a
  similarity in page units (centre, width, angle). Every change is an `ImageEdit` (`inverse` = undo) inside an `ImageEditCommand`; selecting, moving, resizing, turning, cut/copy/paste/duplicate/delete go through the SAME `SelectionState`,
  `SelectionController`, `Similarity2D` and `CompositeCommand` as strokes (`ImageSet`, `ImageClip`, `ImageItemHandler`; `ZRank`: strokes above images decide taps and the order of a loop's sets, never registration order). A loop selects an image
  when at least half its AREA is inside (`ImageSelector`, 24 x 24 samples); a tap picks the topmost image only where no stroke is hit. The eraser never touches images. The pixels are files, not page data: `assets/<sha-256>.img` in the notebook
  directory (`DirectoryAssetStore`, atomic, verified on read; `MemoryAssetStore` when nothing is kept), the original bytes as imported unless the longer side is over 4096 px (`ImageImporter`: re-encoded at 4096, JPEG 0.9 or PNG with alpha). The page file
  (package version 4: the page templates' version 3 and the images' own version 3 merged; every older one reads, see `StorageVersionTests`) holds only ids, sizes and transforms (payload tag 2, `NotebookArchive`, single file version 3); the manifest counts a page's images and holds the new-page template; `Autosaver` saves a page's strokes AND images together.
  Rendering: `ImageRenderResources` draws one textured quad per image (`imageQuadVertex`/`imageFragment`, ShaderSource+Images.swift) in the page's pass after the paper and before the ink (decorator order: paper, `ImageLayerDecorator`,
  `StrokeLayerDecorator`), clipped to the page and edge-antialiased in device pixels, through the same uniforms; the lifted images are drawn by `ImageLiftedLayer` with `PageUniforms.applyLift` (one transform for every kind). Textures
  (`ImageTextureCache`): decoded off the main thread by ImageIO at 512/1024/2048/4096 px (first at most 1024, upgraded when the image is shown larger, never downgraded), mipmapped, trilinear + anisotropic, 192 MB budget, least recently
  drawn evicted, upgrades that cannot fit ask for the next tier down; a flat placeholder with the image's own outline stands in until a texture exists. Do not decode on the main thread, do not rebuild anything because the zoom changed,
  do not draw an image anywhere but in the page pass. Insert: toolbar `image` (SF Symbol `photo`) -> `PHPickerViewController` (no Photos permission) or the pasteboard (the selection menu's "paste", `pasteImage`), via `ImageInsertionController`;
  placed by `ImagePlacement` (60 % of the page width at most) at the middle of the view as the new selection with the lasso in hand.
- PDFs as pages (step 7; plan §20). A PDF page is a PAGE whose background is `PageBackground.pdf(PDFPageRef(asset, index))` (the PDF file, stored ONCE per
  notebook in the same assets directory by SHA-256, hashed once per session; the page's index in it); it is not an item: the lasso, the eraser, undo, the pen, the template picker (it leaves a PDF
  page alone), pull-to-add (a page pulled in after a PDF page is Letter with the new-page template) and the layout (mixed sizes, centred on the widest, fit by that width) treat it as any page. Size = the
  crop box with the page's rotation, 1 unit = 1 pt, scaled uniformly into 200...3200 (`PDFPageSizing`). Import (`PDFImportController`; toolbar `pdf` -> document picker, or Files/share "open in" through `onOpenURL`,
  or `-RAVENINK_TEST_PDF n|encrypted|broken`): off main, `PDFImporter` opens the file once with CoreGraphics, measures the pages, refuses a password-protected one with a message, `put`s it in the assets; the
  pages go in AFTER THE PAGE IN VIEW as one `InsertPagesCommand` (undo takes them all out). Rendering: `PDFRenderResources` + `PDFLayerDecorator` (between the paper and the images: paper, PDF, images, ink),
  a WHOLE-page raster (longer side 1024 px, or 2048 when the glass needs more: an iPhone's page is 740 px tall, 4x less memory; always asked for first) plus 512 px TILES (520 with a 4 px gutter so no seam) at power-of-two levels (2^k px a unit, k 0...5, `PDFTileScheme`) chosen by `PDFTilePlanner`
  (pure; a missing tile is stood in for by a coarser one, then finer ones, then the whole page: never blank), rasterised off main by `CGPDFPageRasterizer` (documents kept open, two instances per file) into
  `PDFTextureCache` (160 MB of its own, beside the images' 192; two rasters at once; priority = the whole page in view, then the tiles nearest the middle; what a frame no longer wants is dropped;
  room is made BEFORE a raster lands (least recently drawn first, finer first, whole pages last; never what the last frame drew, the pinned whole pages or what it asked for), and a raster nobody asked for that still does not fit is dropped: the cache's peak never passes the budget except by the visible set itself). Never rasterise on the main thread, never rebuild a tile because the zoom changed (a new level is new tiles), never draw a
  PDF anywhere but in the page pass. Storage: single file 4 / package 5, page payload 3 (the background kind byte: none, template, PDF), every older version reads (`StorageVersionTests`, `PDFStorageTests`).
- Sample content: the Debug "ink" menu in the app and the launch flags fill pages with generated handwriting
  and the calibration pattern (bars 1, 2, 4, 8 units wide, a ruler); `ContentMatrixTests` probes pixels
  against the camera with them.
- Launch flags (UserDefaults): `-RAVENINK_UI_TEST 1` (publishes the `ink-readout` label: camera, pages,
  phase, frame statistics, strokes, segments, instances drawn, GPU bytes, `template=` and `newtemplate=`), `-RAVENINK_HUD 1`,
  `-RAVENINK_PAGES n`, `-RAVENINK_START bottom`, `-RAVENINK_TEMPLATE <ravenh string>` (the template of a NEW notebook
  or of one that has none stored; a notebook directory or file brings its own), `-RAVENINK_STROKES n`, `-RAVENINK_CALIBRATION 1`,
  `-RAVENINK_SEED n`, `-RAVENINK_SAVE name`, `-RAVENINK_LOAD name` (the flat generation 1 file),
  `-RAVENINK_NOTEBOOK name` (the notebook directory Documents/name.inkbook; a test run or a generated-content run keeps
  nothing on disk unless it is given), `-RAVENINK_FRESH 1`, `-RAVENINK_PENCIL_ONLY 0` (a finger draws; two move),
  `-RAVENINK_PEN "thickness=3,sensitivity=0,sharpness=0,color=FFFFFF"`, `-RAVENINK_ERASER "size=20,mode=precise|stroke"`,
  `-RAVENINK_TOOL eraser|lasso|pen`, `-RAVENINK_TEST_IMAGE WxH` (the image button inserts a generated picture instead of opening the photo picker), `-RAVENINK_TEST_PDF n|encrypted|broken` (the pdf button imports a PDF generated in code: n pages of Letter / A4 landscape / Letter turned / cropped, repeating). The fill and calibration flags apply only to a notebook the run creates, never to one already saved. The readout also carries `pen=`, `pencilOnly`, `undo`,
  `redo`, `saves`, `penCpuMs`, `penWorstCpuMs`, `touchToPresentMs`, `tool`, `eraser=size/mode`, `ring`, `eraserCpuMs`, `eraserCut`,
  `eraserRemoved`, `eraserFragments`, `eraserCandidates`, `dead`, `rebuilds`, `compactions`, `edits`, `held`, and the lasso's `selected`, `selLifted`, `selLayer`, `selBox`, `selectMs`, `liftMs`, `dragMs`, `dragWorstMs`, `dropMs`, `drops`, `loop`, `clip`, `pasteOffer`, `menu`, `shot`, and the images': `images`, `imgPlaceholders`, `imgTextures`, `imgBytes`, `imgPending`, `imgDecodeMs`, `imagesTotal`, `selImages`, `assetFiles`, `assetBytes`, `footprintMB`, `imported`, `importMs`, `importFailures`, and the PDFs': `pdfPages`, `pdfTiles`, `pdfFallbacks`, `pdfTextures`, `pdfBytes`, `pdfPending`, `pdfWaiting`, `pdfRasterMs`, `pdfFailures`, `pdfTotal`, `pdfImported`, `pdfPagesImported`, `pdfImportMs`, `pdfImportFailures`. The HUD (fps, worst frame, dropped,
  zoom, centre, ink counts, touch-to-present, samples per frame, pen CPU, eraser CPU and counts, GPU edits) has a Debug-only toggle in the app, next to the "ink"
  sample-content menu and the "latency" menu (predicted touches, frame-start consumption, drawable count).
- Checks: `npm run test:ravenink` (`core` = InkCore only, `ui`, `build`; `RAVEN_SIMULATOR`,
  `RAVENINK_FRAME_BUDGET_MS` / `RAVENINK_WORK_BUDGET_MS`: 50 / 25 on the simulator, use 12 / 5 on an iPad Pro).

## Terminal app (Bun + TypeScript + OpenTUI, `tui/`)

- **Rebuilt in Bun + TypeScript on OpenTUI core** (owner 2026-11-19; plan
  `.claude/plans/2026-11-19-raven-tui-bun-opentui.md`; the Rust app was archived, then
  deleted on 2026-11-28 — `git show 0776b08:archive/raven-tui-rust/README.md`).
  **The desktop app was the behaviour reference** (owner 2026-11-19; deleted 2026-11-28 — its
  behaviour stays the spec, frozen in the tests: `test/parity`, the golden files, the fixtures):
  where the terminal app differs from it it is either a v2 terminal choice (vim keys, one page at a time, settings.toml,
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
  iTerm2 pixels). `src/engine` holds the TypeScript that used to be the shared notes engine, moved in
  on 2026-11-28 (schema, titles, knowledge, refine, embedSize, graph model/degree/cohesion; tests in
  `test/engine`). `tui/golden` holds frozen expectations the app is replayed against
  (`test/golden`); only `vim.json` is still regenerated (from the real vim).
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
  `~/.local/bin/raven-tui`. It never opens another app's database, and it is only ever the terminal
  app — iOS and the server keep their own behaviour (D2: Anthropic refine).
- Verification: `npm run check:tui` (fmt, clippy `-D warnings`, every test, golden) is the bar for
  any change under `tui/`; `npm run test:tui:perf` for anything near a budget (v2 §7 "Budgets"; it
  prints the figures; memory is held to 80 MB as **live** memory — the physical footprint minus
  the freed pages libmalloc still holds, because the raw footprint flips between ~64 and ~90 MB
  from build to build with the same live heap, `perf/budgets.rs` `Memory`), `npm run test:tui:sync` when sync
  or the wire format changes. A snapshot change is a
  failure until reviewed (`INSTA_UPDATE=no`).
- **`~/.raven`** (v2 V1, `raven-store` `paths.rs`): `settings.toml` (what the owner edits: server_url,
  openai_api_key (a leftover api_token is ignored), `[refine]`, `[display]`, `[graph]`; created from `settings::TEMPLATE`,
  never rewritten except by `raven-tui settings set`), `raven.db`, `blobs/`, `state.json` (what raven
  remembers by itself — the old `twozero.*` keys that are not settings), `lock`, and `dev/` with the
  same layout for `IS_DEV=true` (a dev run touches only `dev/`). Dir 0700, files 0600
  (`raven_store::fsx`; a widened settings.toml is narrowed at start / reload and the status row says
  so). `RAVEN_USER_DATA_DIR` replaces `~/.raven` (every test sets it). A settings.toml that does not
  parse keeps the last good values and the status row says `settings.toml:<line>: …`; unknown keys
  warn once. The environment wins for its run and is never written (`RAVEN_API_URL`,
  `OPENAI_API_KEY`; `RAVEN_TEST_OPENAI_URL` pins refine to a loopback fake). `raven-tui settings` (edit in `$VISUAL`/`$EDITOR`/`vi`),
  `settings path`, `settings set <key> <value|->` (stdin; comments kept, `toml_edit`), `settings
  check`; in the app `:settings` runs `settings.edit` (`:settings check` says what is in use and
  syncs once): the runtime pauses the input thread (`InputControl`), leaves the alternate screen,
  runs the editor, comes back and `settings::reload` applies a changed server / token (sync restarts)
  or images mode. There is no settings screen and no connections (the Linear title
  lookup is gone).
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
  (rusqlite: schema v1–v4 ported from the TypeScript schema (now `src/engine/schema.ts`), note repo, paths,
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
- Golden files: `tui/golden/cases/*.json` in, `tui/golden/expected/*.json` out, replayed by
  `test/golden`. They were generated from the TypeScript originals (the deleted desktop and engine code, CodeMirror,
  d3-force-3d) until those were deleted on 2026-11-28 and are frozen now; `vim.json` is still
  generated by `scripts/tui-golden/vim.mjs` and checked by `npm run test:tui:golden`.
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
  `editorExtensions.ts` and CodeMirror's Enter / Backspace in markdown are held to CodeMirror's behaviour by
  the frozen `golden/expected/editor.json`.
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
- Sync (`tui/crates/raven-net`: `sync.rs` is the port of the former TypeScript sync engine (`push`, `pull`, `index`),
  `scheduler.rs` / `status.rs` of `scheduler.ts` / `statusStore.ts`; `raven-tui/src/sync_worker.rs`
  runs it off the UI thread). The terminal app is one more device with its own database and
  cursor. Server: `RAVEN_TEST_API_URL` (loopback only, pins the run) → `RAVEN_API_URL` →
  `server_url` in settings.toml → `http://localhost:8080` under `IS_DEV=true` → production
  (`server.rs`; its constants are checked against `apiUrl.ts`). No token is sent (the tailnet is the access
  control; a leftover `api_token` in settings.toml is ignored). `:settings` opens settings.toml, `:sync`
  syncs now; the sync status is at the right of the page header (a click syncs) and an unreachable server reads "can't reach server — on tailscale?". HTTPS is rustls (ring provider)
  verifying against the operating system's trust store; no OpenSSL.
- Sync tests never leave this machine: `raven-testkit`'s `FakeApi` models
  `backend/internal/sync/service.go` on a loopback port (`raven-net/tests/sync.rs` is
  `sync.test.ts` case for case; `tests/flows/{sync,settings_toml}.rs` and `tests/pty/{sync,settings_toml}.rs`
  are the desktop's `sync-conflict` / `api-token` specs), every test client is `LoopbackOnly`, and
  the pty tests read the process's sockets from the OS (`lsof`). `npm run test:tui:sync`
  (`tui/scripts/sync-roundtrip.mjs`) is the only run with a real server, and it builds it itself.
- More ports in `raven-core`, each held to its TypeScript original by a frozen golden file
  under `tui/golden/` (`cases/*.json` in, `expected/*.json` out): `knowledge/` (`knowledge.ts`),
  `workspace.rs`, `date_groups.rs` (+ `time.rs`: the caller passes the time zone), `graph/`
  (graph model, degree, cohesion, symbols), `share_links.rs`, `app_links.rs`. Positions in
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
  the TypeScript refine (now `src/engine/refine.ts`; manager, chunking, tidying, report; `golden/expected/refine.json`) and
  `raven-core::export` of `markdownToHtml` / `buildNoteHtml` (frozen `golden/expected/exportHtml.json`, byte for byte;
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
  /api/sync/push`, as the desktop's `updateNote` + push); "copy link"
  stays `:link` only (the desktop note menu has none). Tests: `flows/note_public_link.rs` on
  the loopback fake API.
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
  "export pdf…" prints through an installed `raven-desktop` binary when one exists (`RAVEN_DESKTOP_BIN`,
  `/Applications/raven.app`, `PATH`) and otherwise saves the `.html`; the desktop app can no longer
  be built here, so no test prints a real PDF any more (`test:tui:pdf` went with it).
- The graph page (`raven-tui/src/graph/`, phase 7; view only since v2 V7). `sim.rs` is d3-force's tick over flat `f32`
  arrays — link springs, the repel on a Z-order quadtree (θ² = 0.81), the centring step,
  `raven_core::graph::apply_cohesion`, the velocity step — and is held to the real thing by
  the frozen `golden/expected/graphSim.json` (d3-force-3d's output with the cohesion force,
  position by position with θ = 0, by shape with the quadtree). `worker.rs` is the graph thread: it builds the model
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
  the frozen `golden/expected/attachments.json`. A test drives the thread's state inline (`Harness::files`), with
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
- **Terminal app**: `bun test` files under `tui/test` (see "Terminal app" above: unit, engine,
  screens, flows, pty, golden, parity). Fixtures live in `tui/test/fixtures`. The owner's TS rules
  hold for tests too (no comments, no `as` / `!`, `test/rules.test.ts`).
- **ravenink / raven native**: XCTest (`swift test` in `mobile/ink`, `raveninkUITests`; raven native's own
  targets); never a production request — UI tests pin `RAVEN_TEST_API_URL` to loopback.
- **Backend**: Go `_test.go` next to the package; `go test ./...`.

<!-- parallels-score
tui: npm run check:tui
ink: npm run test:ravenink core
go: cd backend && go vet ./... && go test ./...
docker: B="docker compose -p raven-score-backend -f backend/docker-compose.yml -f backend/docker-compose.local.yml"; D="docker compose -p raven-score-dev -f docker-compose.dev.yml"; $B build && $B up -d --wait && curl -fsS "http://$($B port twozero-api 8080)/health" && $B down -v --remove-orphans && $D build && $D up -d --wait && $D down -v --remove-orphans
invariants:
  - the three apps share no code; only the server API
  - AGENTS.md is a symlink (git mode 120000) to CLAUDE.md
  - no .env committed or created in the checkout
-->
