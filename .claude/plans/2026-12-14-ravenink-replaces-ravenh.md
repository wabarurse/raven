---
id: ravenink-replaces-ravenh
date: 2026-12-14
status: plan (step 1 of PR 9; no code yet). Written by the author (sonnet) on top of PR 8 (`80f5ce6b`); an opus reviewer builds, tests and measures after the code. Nothing is deployed; the owner merges.
builds_on: [ink-engine, three-apps-only, feat-ravenh-app]
---

# PR 9: ravenink replaces ravenh

Owner, 2026-12-14: "open pr 9 to compeltely replace the hnotes app with ravenink".

Outcome: ravenink (`mobile/ink`) is THE handwritten-notes app. ravenh (`mobile/hnotes`, PencilKit) is deleted from the repo. Nothing of the owner's
handwritten notes is lost: every notebook ravenh pushed to the server is imported into ravenink (strokes, pages, templates, backgrounds, pictures, bookmark,
title, order, dates) by an importer that only ever reads the server.

Style: Swift + Metal, layered (a layer knows only the ones above it in the list), OOP/SOLID, patterns where they fit (strategy for the drawing decoder and the
source, factory for the page/background mappers, observer for progress, command-like ledger). One PR, built in commits that each pass `swift test`.

## 0. What was read (so the plan names real things)

- **Server** (`backend/internal/hnotes`): `GET /api/hnotes/sync/snapshot` = every LIVE hnote with its page tree (`Hnote{id,title?,isPinned,layout pages|infinite,createdAt,updatedAt}`,
  `HnotePage{id,position,drawingUrl?,previewUrl?,backgroundUrl?,template,images[{id,x,y,width,height,rotation,url}]}`); the bytes are at
  `GET /api/hnotes/{id}/pages/{pageId}/blobs/{drawing|preview|background}` and `…/blobs/images/{imageId}` (all under `/api`, so the token guards them). Trashed hnotes
  (ravenh's trash syncs as a soft delete) are NOT in any read route (`deleted_at IS NULL`): they cannot be imported (see Owner questions).
- **ravenh** stores a drawing per page as a `PKDrawing.dataRepresentation()` ("BASE 1x": zoom is not baked into the file). Page geometry: a paged page is Letter-shaped (8.5:11) and
  `pageNaturalWidth` = the iPad's SHORTER screen side − 32 (`stableContentWidth − 2·pageMargin`), so the file's points are "natural points" of the device the strokes were written on, and the file
  does not record that width. A PDF import is rasterised on the device (150 dpi PNG per page, `background.png`; the PDF itself is not kept), drawn `scaleAspectFit`, centred, on a white page.
  Images are normalised 0..1 fractions of the page (top-left anchored), rotation in radians, drawn `scaleAspectFit` in their box. "Bookmark" = `isPinned`, per notebook (ravenh has no per-page bookmark).
  Infinite (Freeform) notebooks: ONE page record whose drawing lives in an unbounded canvas (strokes at negative coordinates are legal), the grid anchored to canvas (0,0) in units of the Letter width.
- **ravenink** already has: ravenh's six templates (`PageTemplate(string:)` reads ravenh's strings), a page of any size (`Page.size`, a custom `PaperSpec` is stored), PDF-backed pages (the PDF/scan/"image page" road:
  `ImagePagePDF` makes a one-page PDF around a picture, stored once by hash in the notebook's assets), pictures as items (`ImageItem`: centre, width, angle, crop), strokes as chains of quadratic segments with a
  per-node radius and a colour with alpha (`Stroke`), the library (`NotebookLibrary.adopt/insert`, `NotebookRecord`), the sync to `/api/inknotes`, PDF/PNG export, search, bookmark, tabs, token + server settings.
- **PencilKit is available on the Mac** (macOS 14 SDK: `PKDrawing`, `PKStroke`, `PKStrokePath`, `PKInk`), so fixtures are real `PKDrawing`s built and serialised in the unit tests, on the Mac, no simulator.

## 1. The importer (item 1)

### 1.1 Layers

```
InkCore     (pure)   unchanged except: NotebookRecord-free value types only
InkImport   NEW target, depends on InkCore + InkLibrary + InkRender (ImagePagePDF, ScanImageEncoder). Foundation + CoreGraphics + ImageIO; `import PencilKit` only in
            PencilKitDrawingDecoder (`#if canImport(PencilKit)`), so every other file is testable without it. `swift test` runs it on the Mac.
ravenink    SwiftUI: an "Import from ravenh" section in Settings and a banner on an empty library; `ImportModel` (observer of the importer's progress). Never touches a file or HTTP.
```
`InkImport` files (one type each):

| type | role (pattern) |
|---|---|
| `HnoteSource` (protocol) + `ServerHnoteSource` | strategy: `snapshot()`, `data(of: blob)`. The server one goes through the existing `ApiTransport` (token on every call, `RAVEN_TEST_API_URL` in tests, a fake in unit tests). READ ONLY: the type has no method that writes, and a test runs the importer against a transport that fails the test on any non-GET. |
| `HnoteDTO` | `Decodable` mirror of the snapshot (exact JSON keys of `service.go`). |
| `DrawingDecoder` (protocol) + `PencilKitDrawingDecoder` | strategy: `Data` → `DecodedDrawing { strokes: [DecodedStroke{ink kind, rgba, points[x,y,size w/h,force,time], masked ranges, transform applied}] }`. The PencilKit file is the only one that imports PencilKit. A `FakeDrawingDecoder` in tests. |
| `StrokeConverter` | pure: `DecodedStroke` → `[Stroke]` (see 1.2). |
| `PageGeometry` / `NaturalWidthEstimator` | pure: natural width of the device a notebook was written on (see 1.3). |
| `BackgroundMapper`, `ImageMapper`, `TemplateMapper` | factories: hnote page → `Page` + its background asset / `ImageItem`s (1.4). |
| `InfiniteMapper` | pure: the Freeform drawing → one page + the offset (1.5). |
| `NotebookAssembler` | builds one notebook in a STAGING directory with `NotebookStorage` (the same writer the app uses), nothing in the library yet. |
| `ImportLedger` | `Documents/ink-library/hnote-import.json`: hnote id → notebook id, hnote `updatedAt` at import, counts (pages, strokes, images), result (`imported`/`skipped`/`failed(reason)`), importedAt. Atomic writes, never replaced when unreadable. |
| `HnoteImporter` | the use case: plan → for each notebook (stage → verify → adopt into the library → ledger). Observer: `HnoteImportObserver` (`planned(n)`, `notebookStarted(i, title, pages)`, `pageDone(j)`, `notebookFinished(result)`, `finished(summary)`); cancellable. |

### 1.2 PencilKit stroke → ravenink stroke (what maps to what)

- **Points.** `PKStrokePath` control points (already dense, about the touch rate) with `PKStroke.transform` applied, converted from the hnote's natural points to page units by `k = 612 / naturalWidth` (1.3).
  The chain is the exact quadratic B-spline through them: nodes alternate (midpoint(p[i-1],p[i]) end, p[i] control, midpoint(p[i],p[i+1]) end), first and last node = the first/last point, so the curve is C1 with no
  fitting error beyond PencilKit's own spline; points closer than 0.12 page units to the last kept one are dropped first (tolerance below the 0.2 view-point fit tolerance of the pen), a single point = a dot. A stroke of fewer than 2 distinct points is a dot.
- **Width / pressure.** Node radius = `(size.width + size.height) / 4 · k · inkFactor`. `PKStrokePoint.size` already carries the pressure and speed response PencilKit rendered (so force is not applied twice; `force` is kept only to
  decide "has pressure" in the report). `inkFactor` is 1 for `.pen`, `.monoline`, `.fountainPen`, `.pencil`, `.crayon`, `.watercolor`; the one calibration constant is a named `ImportCalibration.penWidth` measured in a test that renders the same
  `PKDrawing` with `PKDrawing.image(from:scale:)` on the Mac and compares the ink's pixel width/height against ours (tolerance 15 %); radius floor 0.03 (the engine's `minimumRadius`).
- **Colour.** `PKInk.color` literally (sRGB, extended components clamped, like `InkColor(extendedRed:…)`); ravenh exports "light-trait ink", so literal is what its previews showed. PencilKit's dark-mode inversion of black/white is NOT applied
  (ravenh's palette is literal, and white is its first swatch).
- **Highlighter** (`PKInk.InkType.marker`; ravenh removed it from the UI on 2026-11-18 but old strokes keep it): colour alpha 0.35 (`ImportCalibration.markerAlpha`), radius from the stored size (already ×3 at draw time), round caps (the engine has no flat cap),
  stays in drawing order. Translucent ink composes per stroke with the engine's per-stroke union, so overlapping marker strokes do not double up. Reported as `markerStrokes` in the summary.
- **Eraser cuts.** A `PKStroke` with `maskedPathRanges` (partial erase) becomes one stroke per VISIBLE range (same colour, same group), so what was erased stays erased and nothing is dropped.
- **Order** is the drawing's stroke order (z-order preserved). Stroke ids are assigned in that order from the notebook's counter.
- **Never silently dropped.** Every `PKStroke` yields ≥ 1 stroke or an entry in the notebook's report (`droppedStrokes` with the reason: zero points, non-finite coordinates). A page whose drawing cannot be decoded is imported EMPTY with a warning, the
  notebook is marked `partial` in the ledger and the raw `.drawing` bytes are kept in the notebook directory as `import-failed/<page>.drawing` so a later build can retry; the importer never reports a page as fine that it could not read.

### 1.3 Page size and the natural width (the one thing the file does not record)

A paged hnote page is Letter-shaped, ravenink's default page is Letter (612 × 792): so `k = 612 / naturalWidth`, and a stroke keeps its place relative to the page and to the ruling. `naturalWidth` is estimated per notebook, in this order:
1. the PNG header width of the first page `preview.png` ÷ 2 (ravenh exports previews at scale 2 of the page bounds; a paged preview IS the page; read from the file header, no decode);
2. the shorter side of the importing device's screen − 32 when the importer runs on the iPad (ravenh used the same iPad);
3. the constant **788** (an 820 pt-wide iPad's short side − 32), one named constant `ImportCalibration.defaultNaturalWidth`.
The chosen width and its source are in the ledger and the report; a notebook's "unit" can be changed afterwards by re-import-as-copy with an override (an owner question: does he want a picker for it, "which iPad did you write on").
Wrong guess = ink slightly too large or small on the page, never cut off or lost: strokes are sized from the same k as the page, and the importer ASSERTS that the scaled drawing's bounds fall inside the page (else it grows the page, see 1.5).
Page size: 612 × 792 for every paged page; PDF-backed pages keep Letter (the strokes were written on a Letter-shaped page, the backdrop was aspect-fit inside it, see 1.4).
Template: `PageTemplate(string: page.template)` (blank/grid/lined × light/dark: ravenh's own strings), the notebook's `newPageTemplate` = the last page's template. `PageGrid` is already ravenh's (a fixed cell count across the page width), so the ruling lands where it was.

### 1.4 Backgrounds, pictures, bookmark, titles, order, dates

- **PDF / image backgrounds** (`backgroundUrl`): ravenh kept a 150-dpi PNG per page. The PNG is aspect-fit centred on a white Letter bitmap (as ravenh drew it), encoded JPEG 0.92 (`ScanImageEncoder` with a quality parameter, long side cap 2200 px, nothing is
  down-scaled at 1275 × 1650) and made a one-page PDF by `ImagePagePDF` (byte-stable: the same picture = the same asset hash), imported as a `.pdf` background page of 612 × 792. Strokes and pictures sit on top at the same page coordinates. The page's template is
  ignored when it has a background (as in ravenh). Honest limit: the original PDF vectors/text are not on the server, only the raster; ravenink shows the raster (sharp to about 2× the fit).
- **Pictures** (`images[]`): the PNG is stored as an asset (`AssetStore`, SHA-256 name, shared across pages); `ImageItem` centre = ((x + w/2)·612, (y + h/2)·792), width = the aspect-fit width of the picture inside the w·612 × h·792 box, angle = rotation. A missing/corrupt
  picture blob is a report line, not an abort.
- **Bookmark** `isPinned` → `NotebookRecord.bookmarked`. **Title** = trimmed title, `nil`/empty → "Untitled" (ravenh shows "untitled"). **Order** = `position` (ties by `createdAt`, then id). **Dates**: `createdAt` = hnote.createdAt, `editedAt` = hnote.updatedAt (so the library order by modified is
  ravenh's). The cover is redrawn by the engine (`coverStale = true`). The record is `dirty` so ravenink's own sync pushes it to `/api/inknotes` once that exists.
- **Previews** (`preview.png`) are not imported: the engine draws its own covers/thumbnails from the notebook.

### 1.5 Infinite (Freeform) notebooks — never drop content

ravenink's engine is a vertical stack of fixed-size pages; there is no unbounded canvas and PR 9 does not build one. Default mapping: **the whole canvas becomes ONE page of exactly the content's size.**
- Content bounds = union of all stroke bounds (with radii), all image boxes (centred, rotated), plus the minimum margin of 6 % of the unit width on each side (ravenh's own export margin), at least one Letter page.
- The page's origin is the content's top-left rounded DOWN to a multiple of the grid pitch, so a grid-ruled canvas keeps its cells aligned with the ink it was written on. Everything is translated by that origin. Page size is capped at 16 000 units a side (a Freeform canvas of
  26 Letter pages across); a canvas beyond the cap is split into a row-major grid of pages of at most the cap, and a stroke that crosses a seam is cut at the seam into pieces of one group (the eraser's own representation), so even then no ink is lost. The split is exercised by a test with a canvas past the cap.
- Its paper is a `.custom(PaperSpec)` (stored by the file format) with the grid pitch of a LETTER page (`PageGrid.goodNotes.pitch(pageWidth: 612)`), not the big page's, so cells stay the size the owner wrote on.
- Camera: ravenink opens a notebook at its first page's fit; for an imported infinite notebook the first open lands on the content (a `NotebookRecord` hint, "jump to content", ported in 6) instead of the empty top-left of a huge page.
- Honest limit: you cannot write past the page's edge (it has the 6 % margin plus room: a "grow page" action is an owner question).

### 1.6 Idempotent, resumable, progress, read-only

- **Idempotent.** The notebook's id IS the hnote's id (lowercased UUID; a non-UUID id gets a UUIDv5-style id from its SHA-256, recorded in the ledger). A second run finds the record in the library (or the ledger) and skips it: no duplicates even if the ledger file is lost.
  A hnote changed on the server after its import (its `updatedAt` is newer than the ledger's) is NOT overwritten (ravenink may have edited the imported notebook since): the summary lists it, and "import again as a copy" (a new id, title "<title> (imported again)") is an explicit tap.
- **Resumable.** Each notebook is built in `Documents/ink-library/import-staging/<id>/` (a leftover from a crash is deleted at the start of a run) and adopted into the library in one step; the ledger line is written after the adoption (a crash in between is repaired by the id match
  above). A killed app, a lost connection, a 401 or a full disk stops with "n of m done" and the next run does the rest; a notebook that failed is retried, one that succeeded is not touched. Network errors are retried 3 times with back-off per blob.
- **Progress.** Observer → `ImportModel` → the Settings section: "reading the server…", "12 notebooks found", a bar with "notebook 3 of 12 · page 4 of 9 · <title>", cancel (finishes the notebook in hand), then the summary: imported / skipped (already there) / changed-since / failed with reasons, stroke and page counts, warnings (pages with undecodable drawings, missing pictures,
  natural-width guess), and a "copy report" button. The ledger is also shown per notebook ("imported 14 Dec · 1 240 strokes").
- **Read only.** `HnoteSource` has GET methods only; `ServerHnoteSource` sends no body; there is no code path that writes or deletes an hnote (a test with a transport that fails on any other method). Pushing the imported notebooks goes to `/api/inknotes` only, by the existing sync.
- **Where it runs.** Settings → "Import from ravenh" (server URL and token are the sync settings' own, so nothing new to enter); the empty library shows a one-line banner "your ravenh notebooks can be imported (settings)". Never automatic. Large notebooks are built on a background queue, one at a time (memory bounded by one notebook).

### 1.7 Tests

`swift test` (InkImportTests, Mac): real `PKDrawing` fixtures generated in the tests (`PKStroke(ink:path:)` with pressure ramps, a loop, a dot, a transformed stroke, a marker stroke, a stroke with `maskedPathRanges`, the same through `dataRepresentation()` → decoder, plus a 3 000-stroke drawing for speed (budget: < 1 s on the Mac)); converter: counts, bounds
within 0.5 unit of the PencilKit path bounds × k, widths against `PKDrawing.image` (tolerance 15 %), no NaN, order kept, masks split; geometry: natural-width estimation from a PNG header; templates (all six strings, empty, unknown); pictures (fractions → items, rotation, aspect-fit); background (letterbox composite, asset
hash stable); infinite (content bounds, grid alignment, past-the-cap split with a seam-crossing stroke, nothing lost: ink length before = after); assembler → `NotebookStorage.readAll` round trip; ledger (atomic, unreadable index kept); importer with a fake source: idempotent rerun = 0 new, resume after a failure at notebook 2, killed between adoption and ledger, changed-since, copy-as-new, cancel, corrupt drawing = empty
page + warning + raw kept, missing picture, a 401, only GETs, progress events in order.
**Real API** (`npm run test:ravenink:sync`, docker dev stack, extends the existing `RealServerTests` run: own `-p`, ephemeral ports, token on): seeds hnotes the way ravenh writes them (`POST /api/hnotes/sync/push` with the manifest, `PUT …/blobs/drawing|preview|background`, `…/blobs/images/<id>` with the bytes of real PKDrawings;
a paged notebook with a grid page, a PDF-background page and a picture, a bookmarked one, an infinite one) → import through the real `ServerHnoteSource` → compare against what was seeded: notebook count, titles, order, bookmarked, page count, per-page stroke count and bounds (± 0.5 unit), image count and
box, background asset present, ledger; a second run changes nothing; hnotes on the server byte-identical before/after (snapshot compared). Then the existing push of the imported notebooks to the real `/api/inknotes` and a pull on a second device (the whole road).

## 2. Server and the deploy order (item 2)

- Code only; nothing is deployed, no migration is run anywhere but the throwaway dev stack. `backend/internal/hnotes` and its tables and routes STAY untouched (read-only import source, ravenh keeps working until the owner removes it). The inknotes code and migration 0020 are PR 8's; PR 9 adds no
  migration. Changes allowed in `backend/`: none planned except a test (below) and, if the importer needs it, nothing new on the wire (the snapshot and blob GETs are enough).
- Deploy order, written for the owner into README "Replacing ravenh" and `.claude/memory-bank.md` (not done by an agent; his go-ahead only):
  1. **Before anything**: in ravenh (still installed) Settings → confirm the sync status says nothing is pending (every notebook is on the server; the importer reads the SERVER, not the iPad's database); restore any trashed notebook he still wants (the server hides trash).
  2. Merge the stack and **deploy the backend with migration 0020** (Dokploy; `RAVEN_API_TOKEN` is already set). From now `/api/inknotes/*` exists. Check: `GET /api/inknotes/sync/snapshot` with the token answers 200 `{"notebooks":[]}`.
  3. **Install ravenink** (Debug or Release build from this PR) beside ravenh on the iPad. Settings → server + token (the same ones as ravenh).
  4. **Import**: Settings → "Import from ravenh" → run; read the summary (counts per notebook), open a few notebooks and compare with ravenh. Let ravenink sync (the imported notebooks go up to `/api/inknotes`). Re-running is safe.
  5. Keep ravenh installed and the hnotes server tables for a while (his decision). raven-tui meanwhile shows ink notebooks (item 3).
  6. **Later, only after he confirms on the iPad**: delete ravenh from the iPad, then a follow-up PR removes `backend/internal/hnotes`, its routes, and a down-then-forward migration dropping `hnotes`, `hnote_pages`, `hnote_page_images` and the `hnotes/` blobs. Not in PR 9.
- Because ravenink's cover is drawn on the device, the sync engine learns to upload it (3): backend `PUT /api/inknotes/{id}/blobs/cover` already exists (PR 8); a Go test for it is added if missing.

## 3. Other users of hnotes (item 3)

- **raven-tui** (`tui/src/net/remote.ts`, `tui/src/app/hnotes/*`, list mode "hnotes", `STATE_KEYS.HNOTES_SORT`): a `HandwrittenSource` strategy in `src/net/`:
  `listHandwritten(api)` = `GET /api/inknotes/sync/snapshot`; a **404** on the route (the server has no inknotes yet) or an empty result with hnotes present falls back to `GET /api/hnotes` (today's behaviour, unchanged); both present (after the import, before hnotes are removed) = the ink notebooks, and any hnote whose id equals an ink notebook id is hidden (the importer
  keeps ids equal). The wire type `InkNotebookWire` (zod, exact keys of `inknotes.Notebook`) maps to the existing `Hnote` view type (`layout: "pages"`, `isPinned = bookmarked`, `updatedAt = editedAt`, `previewUrl = cover`), so the list, sort (modified/created), bookmark mark and pane keep one code path.
  A notebook's pane shows its **cover** (`GET /api/inknotes/{id}/blobs/cover`, page 1 as ravenink drew it) and "n pages"; pages are `.rinkp` binaries the terminal cannot draw, so no per-page preview (hnotes keep theirs through the fallback). Bookmarking an ink notebook from the terminal is not offered (a bookmark is a push with hashes; ravenink owns writes): the key says
  "ink notebooks are view only" like hnotes' other edits do. The empty message becomes "no handwritten notes yet. they are written on the ipad (ravenink)."
  Tests: `check:tui` stays green; new flow tests with a fake server for: inknotes present, 404 → hnotes fallback, both → ink + hidden duplicates, cover preview, view-only bookmark, empty text; a snapshot of the list rows.
- **ravenink uploads its cover** (needed for the terminal preview): `SyncEngine` PUTs `blobs/cover` (PNG from `Caches/ink-previews`, tracked in `SyncMark.uploaded["cover"]` by hash) and pushes `hasCover: true`; a device that downloads a notebook with a cover keeps drawing its own. Tests: the fake-server sync suite + the real-API round trip fetches the cover.
- **raven native** (`mobile/notes/ravenNotes/App/AppConfig.swift`): two comments name ravenh ("the URL ravenh and raven-tui default to") — reworded to ravenink; no code reads hnotes (checked: `rg -i hnote mobile/notes` finds only comments and the golden fixtures' titles, which are frozen test data and stay). `npm run test:ravennotes` is re-run.
- Server other readers: `backend/internal/files`, `links`, `share` mention hnotes (file ownership checks, graph nodes). They keep working (tables stay); listed in the report so the later removal PR knows them.

## 4. Repo (item 4)

- `git rm -r mobile/hnotes` (project, sources, tests, scripts). `mobile/icon.icon` stays (ravenink and raven native reference it by relative path; ravenink's project already does).
- Scripts: `test:ravenh` removed from root `package.json` (and `mobile/hnotes/scripts/test.mjs` goes with the folder); `test:ravenink` / `test:ravenink:sync` stay and `test:ravenink:sync` grows the import round trip; `check` docs updated. The Makefile's comment about ravenh and the `link-agents` target stay.
- `AGENTS.md` (CLAUDE.md is the symlink; `git ls-files -s AGENTS.md` must stay mode 120000): "exactly three apps" = raven native, **ravenink**, raven-tui; the amendment paragraph (ravenink as a fourth test bed) is rewritten to "ravenink is the handwritten-notes app (replaced ravenh on 2026-12-14)"; the ravenh section (a ~100-line description of its layout and canvas) is replaced by a ravenink section
  (layers, the importer, the deploy order) and the history pointer `git show <last commit with mobile/hnotes>:mobile/hnotes/...` is given for what was deleted; the verification loop loses `test:ravenh`; "Which server an app talks to" and the token paragraph name ravenink.
- `README.md` (tables, the "ravenh and raven native: Settings → api token" sentence, the layout tree), `.claude/memory-bank.md` (a dated entry: ravenh removed, ravenink the app, the import, the deploy order; older ravenh sections kept as history, marked "deleted 2026-12-14").
- CI: there is no `.github/` in the repo (checked); nothing to change. `docker-compose*`, `backend/docker-compose*.yml` mention hnotes only as server tables (stay).
- The three-apps rule stays: notes (raven native), handwritten (ravenink), tui.

## 5. App identity (item 5)

Default: **keep "ravenink" and its own bundle id `com.twozero.ravenink`**; display name "ravenink"; icon = `mobile/icon.icon` (already referenced by relative path like the others; the plan only verifies the asset catalog build setting
`ASSETCATALOG_COMPILER_APPICON_NAME=icon` and the icon in the built app). Reason: a different bundle id installs beside ravenh, so the owner can compare and ravenh's local copy and Keychain stay intact until he is sure. Taking ravenh's name/bundle id (`com.twozero.ravenh`) would REPLACE the installed app (his
local SQLite, Keychain token and any unpushed notebook would be at risk) — so it is an owner question, not a default.

## 6. Features of ravenh that ravenink lacks (item 6)

Read ravenh's `Screens`, `Canvas`, `Store`, `Sync`: what the owner uses vs what is only history.

| ravenh feature | ravenink today | PR 9 |
|---|---|---|
| server URL + api token (Keychain) settings | yes (Settings) | — |
| bookmarks, search (title), tabs, rename, delete (asks) | yes | — |
| templates blank/grid × light/dark (+ legacy lined) | yes (ravenh's own strings) | — |
| PDF import / PDF + PNG export, page manager (select, delete, reorder, export) | yes (PDF pages, page panel, `PageExporter`) | — |
| pictures on pages (move/resize/rotate) | yes (image tool, crop) | — |
| scanned pages | yes (ported in PR 8) | — |
| pen presets (colours, widths), eraser (stroke/partial, sizes), lasso, finger/Pencil switch | yes (engine's own, PR 3-5) | — |
| library **sort** (modified / created / title, persisted `ravenh.sort`) | none | **port**: a sort menu in the library header, `LibrarySort` (pure, tested), persisted in UserDefaults; default modified (new → old); bookmarked first like ravenh |
| **jump to content** + opening an imported infinite notebook at its content | none | **port** (small): `Camera.fit(rect:)` of the page's ink bounds, a "go to content" action in the page menu, used on first open of an imported infinite notebook |
| **infinite canvas** (Freeform) | none | **import maps it to one big page (1.5)**; a real boundless canvas is NOT built in PR 9 (owner question) |
| highlighter | none | imported strokes only (1.2); no tool (ravenh removed it from its UI on 2026-11-18) |
| calligraphy / monoline nibs | engine's pen has pressure, thickness, sharpness | imported strokes only |
| **trash** (restore / delete forever, syncs a soft delete) | delete asks first, tombstone syncs, no restore | **skip → owner question** (cheap to port: `deletedAt` and `purge` exist in `NotebookLibrary`) |
| scribble-to-erase | none | **skip → owner question** |
| per-notebook viewport memory (zoom/scroll restored) | none (PR 8 lists it as left out) | **skip → owner question** |
| frame HUD, gesture log | Debug HUD exists | — |

## 7. Order of work (commits; each passes `swift test`)

1. this plan (pushed first; the orchestrator opens the draft PR on it);
2. `InkImport`: DTOs, `PencilKitDrawingDecoder`, `StrokeConverter`, calibration test, mappers, assembler (fixtures) → unit tests;
3. importer, ledger, source, idempotence/resume tests;
4. ravenink UI (Settings section, banner, `ImportModel`), UI tests (fake source launch flag: seeded hnotes, import, notebooks appear with the right counts), iPad + iPhone;
5. cover upload in the sync, real-API import test in `test:ravenink:sync`;
6. raven-tui list/preview + tests; raven native comments;
7. library sort, jump to content;
8. delete `mobile/hnotes`, docs, scripts, memory bank (last, so every earlier commit can still build ravenh for comparison).

## 8. Checks before the report

`swift test` (mobile/ink: InkCore, InkLibrary, InkRender, InkImport), `go vet ./... && go test ./...` (backend), `npm run check:tui`, ravenink UI tests on a fresh iPad + iPhone simulator of my own (both deleted afterwards; never `simctl shutdown all`), `npm run test:ravenink:sync` with the import test, a Debug device build (`xcodebuild -destination generic/platform=iOS`, no signing needed to compile), `npm run test:ravennotes` (the comment edit). No `.env`.

## 9. Owner questions (defaults stated; none blocks the code)

1. Should ravenink take ravenh's name and bundle id (`com.twozero.ravenh`)? Default no (own id, installs beside). Taking it replaces the installed app.
2. Natural width: the importer cannot know which iPad each notebook was written on; default = the first page preview's width, else 788. Does he want a "written on: 11" / "13" picker in the import?
3. Trashed notebooks in ravenh are invisible to the server's read routes. Restore the ones he wants before importing?
4. Infinite notebooks become one big page; does he want a real boundless canvas in a later PR, or a "grow page" action?
5. Backgrounds from imported PDFs are the 150-dpi rasters ravenh kept (the PDFs were never uploaded). Fine, or does he still have the original PDFs to re-import?
6. Port trash (restore), scribble-to-erase, per-notebook viewport memory? Default: no.
7. Imported highlighter strokes become 35 %-opacity round-capped ink (no highlighter tool). OK?
8. Remove `backend/internal/hnotes` and its tables: when, after he confirms the import on the iPad (a later PR).

## 10. As built (the author's notes; differences from the plan above)

- **Tiling an over-cap canvas**: a stroke or picture that crosses a seam is COPIED into every tile it touches (the renderer clips each copy at its page edge), not cut at the seam. No ink is lost; erasing a
  seam-crossing stroke on a tile leaves its twin on the other. `HnoteConverterTests.testTheInkLengthOfAnInfiniteCanvasIsKeptWhenItIsTiled`. A canvas up to 16 000 units a side is one page.
- **Width calibration** is a function (`ImportCalibration.drawnDiameter`: pen `2·size − 4`, marker 0.48·size, pencil 1.7·size), measured against `PKDrawing.image` on the Mac (PencilKit's `size` is not the drawn width); not a single `penWidth` factor.
- **Paged pages grow only when the pen's CENTRE LINE leaves the page** (a round cap past the edge was clipped in ravenh too).
- **PencilKit on the Mac cannot build a masked stroke** (a crash in `PKDrawing(strokes:)`), so the partial-eraser split is tested through `PathSlicer` (pure) plus an iOS-only test of the real mask; `maskedPathRanges` are the VISIBLE stretches.
- **The ledger** records `failed` too; a failed notebook is retried by the next run. A deleted-since notebook is `removedSinceImport`, never brought back.
- **Cover upload** (`SyncEngine` `blobs/cover`, `hasCover`) was added for raven-tui's preview; the importer's notebooks get their cover from the app's own preview cache once drawn (`NotebookLibrary.coverDrawn` marks a synced notebook dirty when it never had a cover).
- **Library sort** (`LibrarySort`, bookmarked first in every order) and **Go to content** (`ContentFraming`, notebook menu; an imported infinite canvas opens on its content) are the two ports of item 6.
- **Not verified here (only the iPad can show)**: the look of imported ink against ravenh's on the same page (PencilKit sizes for a real Pencil stroke; the calibration is against synthetic uniform-size drawings), the natural width of
  each of the owner's notebooks (the preview rule is exact when the preview exists), a very large infinite canvas, and an import of a hundred notebooks over a slow connection (it is one notebook at a time, resumable).
