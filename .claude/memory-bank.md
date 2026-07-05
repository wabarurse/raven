# TwoZero v2 — Memory Bank

## Project
Personal self-hosted platform consolidating notes, todos, events, habits, files, and email into a single Go API + worker, backed by PostgreSQL + MinIO, deployed via Docker Compose / Dokploy on an Ubuntu server.

## Module
`github.com/wabarurse/twozero2`

## Stack
- **API**: Go 1.23 + Chi v5, port 8080
- **Worker**: Go 1.23, no port (IMAP IDLE + Google sync jobs — Phase 5)
- **DB**: PostgreSQL 16 (pgx/v5 + pgxpool)
- **Migrations**: golang-migrate/v4, SQL files embedded via `go:embed` in `internal/shared/migrations/`, auto-run by `twozero-api` on startup
- **Storage**: MinIO (S3-compatible) — aws-sdk-go-v2, `UsePathStyle=true`
- **Crypto**: AES-256-GCM, `ENCRYPTION_KEY` = 64 hex chars (32 bytes)
- **Reverse proxy**: Traefik v3
- **Frontend**: Electron + React 19 (desktop), Expo bare + React Native (iOS) — future phases

## Decisions
- **No Drizzle**: TDD originally listed Drizzle, but Go backend never imports it and frontend types are hand-written. Replaced with hand-written `.up.sql`/`.down.sql` files + golang-migrate. Pure Go + SQL, no Node toolchain in the backend repo.
- **Migrations auto-run**: `twozero-api` runs migrations before serving. `twozero-worker` does NOT run migrations (avoids race).
- **No auth in v2**: API is network-accessible without token auth.
- **UUID gen**: `gen_random_uuid()` in PG 16 (no extension, no Go UUID package).
- **`updated_at`**: Set via `BEFORE UPDATE` trigger, never by application code.
- **Soft deletes**: All 7 feature tables carry `deleted_at TIMESTAMPTZ`; all list queries append `WHERE deleted_at IS NULL`.
- **Categories removed (migration `0004_remove_categories`)**: `categories`/`subcategories` tables and every feature table's `category_id`/`subcategory_id` columns were dropped, replaced by a generic `links` table (`internal/links/`) that connects any two entities by `(type, id)` pairs. The original TDD's category-based API contracts are stale — read feature tables' actual columns, not the TDD, when in doubt.
- **`files` create is single-step**: unlike `hnotes` (insert row with null keys, then `PUT .../drawing` later), `files.storage_key` is `NOT NULL`, so `POST /api/files` generates the row's id via a `WITH gen AS (SELECT gen_random_uuid() ...)` CTE in the same INSERT that builds `storage_key`, then uploads to MinIO in the same request (`internal/files/repository.go`, `internal/files/service.go`).
- **`shared.Storage.PutObject` sets `Cache-Control: public, max-age=31536000, immutable`** on every object — safe because every key (hnotes drawings/previews, files originals/thumbnails) is content-addressed by a freshly generated id and never overwritten with different content.
- **Google OAuth is backend-driven, stateless, single-account**: the desktop renderer never talks OAuth directly — `window.open()` on a Google connect link triggers Electron's existing `setWindowOpenHandler` (`desktop/src/main/index.ts`) which hands it to the system browser; the whole code exchange happens server-side (`internal/connections/`). The `state` CSRF param is a self-contained HMAC-SHA256 token (nonce + expiry, signed with `ENCRYPTION_KEY`) — no server-side session store, works across restarts/multiple replicas. Because this is a personal app with one Google account, Calendar+Tasks are always requested together in one consent screen and reconnecting **upserts** the single `application='google'` row via `ON CONFLICT` on a new partial unique index (`connections_google_unique_idx`, migration `0006`) rather than creating duplicates. `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET`/`GOOGLE_OAUTH_REDIRECT_URL` are optional at boot (only validated lazily when the OAuth endpoints are hit) so the server doesn't fail to start without them configured.
- **Connections settings page is desktop-only for now** — no mobile (Expo) equivalent was built; add one later if needed.
- **Stable file proxy URLs (Phase 32)**: file `url`/`thumbnailUrl` returned by the API are NO LONGER direct MinIO URLs. They are stable internal proxy URLs `{API_PUBLIC_BASE_URL}/api/files/{id}/content` and `/api/files/{id}/thumbnail`. The Go server's `serveContent`/`serveThumbnail` handlers (`internal/files/handler.go`) generate a fresh 15-min presigned MinIO URL via `shared.Storage.PresignedURL` and issue a 302 redirect. URLs in note markdown therefore never expire. `shared.Storage` holds TWO s3 clients: `client` (internal endpoint, for Put/Head) and `presignClient` (public endpoint, so presigned URLs are browser-reachable). `API_PUBLIC_BASE_URL` env var (defaults to `http://localhost:{PORT}`) configures the proxy base; set to the public API domain in prod. `files.NewService` now takes `apiBaseURL` as a 3rd arg.
- **`/shared/notesEngine/` — cross-platform notes abstraction (Phase 32)**: a framework-agnostic data layer shared by desktop (Electron/Vite) and mobile (Expo/RN). Contains `types.ts`, `constants.ts` (DEBOUNCE_MS=600, AUTOSAVE_MS=800), `context.tsx` (`NotesEngineProvider`/`useEngineBaseUrl`), `apiFetch.ts` (takes baseUrl arg), `fileUrls.ts`, and `hooks/{useNotes,useFiles}.ts`. Each app wraps its root in `<NotesEngineProvider baseUrl={...} />` (desktop: `VITE_API_URL`, mobile: `EXPO_PUBLIC_API_URL`) and re-exports the shared hooks from its own `hooks/useNotes.ts` & `hooks/useFiles.ts`. The `<NotesEngine noteId initialContent />` COMPONENT itself is platform-specific (DOM strata-editor can't run in RN): `desktop/.../components/NotesEngine.tsx` (CodeMirror, replaces old NoteEditor.tsx which was deleted) and `mobile/src/components/NotesEngine.tsx` (RN TextInput + react-native-markdown-display + expo-image-picker/expo-document-picker for uploads). Resolution: desktop via Vite alias + `tsconfig.web.json` paths; mobile via `metro.config.js` (watchFolders + extraNodeModules) + `babel-plugin-module-resolver` + tsconfig paths. Both tsconfigs pin `react`/`@tanstack/react-query` paths to the app's own node_modules so shared code outside the project tree typechecks.
- **Hnotes are LOCAL-FIRST (July 2026 rewrite, plan `2026-07-01-hnotes-local-first.md`)**: the iPad is the SINGLE WRITER. All mobile reads/writes hit on-device expo-sqlite (`hnotes.db`, schema in `shared/hnoteEngine/src/local/db.ts`) + a file blob store under `FileSystem.documentDirectory/hnotes/` mirroring the MinIO key layout exactly. Sync is push-only (device→server) via `shared/hnoteEngine/src/sync/`: dirty blob PUTs first (`PUT /api/hnotes/{id}/pages/{pageId}/blobs/{drawing|preview|background}` and `.../blobs/images/{imageId}` — raw bytes, no DB writes), then one **full-state manifest** `POST /api/hnotes/sync/push` (all rows every time — partial manifests would break cover-key/position derivations; blob uploads stay gated by per-row dirty flags). One-time hydration pull via `GET /api/hnotes/sync/snapshot`. Sync triggers: app foreground if >24h since last push, app background (fire-and-forget), manual "Sync now" button — deliberately NO BGTaskScheduler. Migration `0008` made `hnote_pages` UNIQUE(hnote_id, position) DEFERRABLE INITIALLY DEFERRED so batch reorders/moves commit atomically. UUIDs are client-generated (expo-crypto). Deletes: local hard-delete + tombstone row → push soft-deletes hnotes / hard-deletes pages+images server-side; orphaned MinIO objects are left behind (Storage has no delete API; keys are deterministic and overwritten on retry). Desktop is STRICTLY view-only (delete buttons removed — a desktop delete would be revived by the next push) and reads the server REST API; previews may be up to a day stale. Hook split: `src/hooks/useHnotes.ts` = server REST (desktop/Vite), `useHnotes.native.ts` = local SQLite (mobile/Metro); the native engine imports `./hooks/useHnotes.native` explicitly for correct types; the sync scheduler is imported as `@hnote-engine/sync/scheduler` (NOT exported from index.ts — it imports react-native). Old per-entity write endpoints + server `import-pdf` (pdftoppm) still exist but are UNUSED by mobile (PDF import is on-device via PDFKit `rasterizePdf`; PDF export composes page preview PNGs via `exportPagesToPdf` in the native module; both are module-level AsyncFunctions on `TwozeroPencilkit`). Desktop typecheck excludes mobile-only shared files via `tsconfig.web.json` "exclude"; mobile tsconfig pins react/expo-* paths to its own node_modules. Old single-page `TwozeroPencilkitView.swift`/`PencilKitView.tsx` were deleted.

## Debugging Native (iOS) Code
- **`NSLog` + Xcode console is the workflow for the PencilKit/hnote native module** (`shared/hnoteEngine/ios/*.swift`). Sprinkle `NSLog("HNOTE_DBG ...")` at the decision points, build+run from Xcode on the real iPad, reproduce, then filter the Xcode console (bottom pane) or Console.app for the `HNOTE_DBG` prefix. This is how the "pencil totally dead" bug was localized — one instrumented build showed exactly where the touch died. Remember: native Swift changes need a **full Xcode rebuild + reinstall** (JS/Metro reload never applies them); do **Product → Clean Build Folder (⇧⌘K)** if an incremental build seems to ignore edits to the local `TwozeroPencilkit` pod (it's a dev pod at `:path ../../shared/hnoteEngine/ios`, referenced in place, so rebuilds do pick up edits — no `pod install` needed unless files are added/removed). The `No such module 'ExpoModulesCore'` markers in the editor are SourceKit-only (pods not indexed) and do NOT affect the build.
- **NEVER gate `hitTest(_:with:)` on Apple-Pencil-vs-finger via `event.allTouches`** — `hitTest` runs *before* `touchesBegan`, so the event's touch set is empty/unreliable there (observed `touches=[]`, so a pencil is misclassified as a finger). A top-of-stack "finger-only" overlay doing this silently swallowed every pencil stroke by returning itself and starving the `PKCanvasView` beneath. Touch *type* is only reliable once touches are being delivered → gate **gesture recognizers** with `allowedTouchTypes` (e.g. `PencilOnlyPanGestureRecognizer`, or `[.direct]` for finger-only taps), not hit-testing. Selection/deselect is a finger-only `UITapGestureRecognizer` on the page itself (`cancelsTouchesInView = false`), letting natural hit-testing route the pencil straight to the canvas.
- **Ink renders ON TOP of images (annotation model)**: image layers are inserted **below** the `PKCanvasView` (`insertSubview(_, belowSubview: canvasView)`), so strokes draw over them. Because that would block finger access to the image's own handles, an image is **lifted above the canvas only while selected** (`selectImage` → `bringSubviewToFront` + `setSelected(true)`; deselect pushes it back below). Selection is page-driven: unselected images sit below the canvas and can't get their own tap, so `HnotePageView.handlePageTap` hit-tests image frames and selects/lifts the frontmost one (or deselects on blank tap); the `shouldReceive` delegate skips only *currently-selected* images. All existing `ImageLayerView` pan/pinch/resize/close gestures are reused unchanged once an image is lifted. Tradeoff: drawing over an image while it is actively selected is briefly blocked (it's above the ink then) — fine, since you're editing it, not writing.
- **Crisp zoom**: the outer `UIScrollView` zooms via a CALayer transform, which bitmap-scales PencilKit's 1× ink → blur. `HnotePageView.setRenderScale` bumps `canvasView.contentScaleFactor`; the Ground view calls `updateRenderScaleForZoom` on `scrollViewDidEndZooming` (and after `setPages`) with `clamp(screenScale × zoomScale, screenScale … 6.0)`.
- **Pen ink = `PKInkingTool(.pen)`** (round caps/joins, smooth, dynamic width from speed+pressure — the fluid GoodNotes look). NOT `.fountainPen`: that's calligraphic/tilt-sensitive and reads as a flat "highlighter"/chisel nib. PencilKit does curve smoothing + velocity dynamics internally — no hand-rolled Chaikin/Bézier pass (the app is native PencilKit, not an HTML5 2D-canvas/pointermove engine). GoodNotes' tip-sharpness / pressure-% sliders have **no** PencilKit equivalent.
- **Canvas edit menu suppressed**: `canvasView` is a `MenulessCanvasView: PKCanvasView` overriding `canPerformAction → false`, killing PencilKit's built-in "Select All"/"Paste" ink menu (the stray text-looking menu that popped up tapping near images).
- **Lasso captures the exact drawn region**: `finishLassoLoop` records `lassoRegion = path.bounds`; `currentSelectionRect()` returns `lassoRegion` (the screen space the user drew — NOT snapping to stroke bounds), falling back to the stroke bbox only after a move clears `lassoRegion`. Works with zero enclosed strokes (Screenshot+Deselect only) or with strokes (drag-to-move; drag preview is positioned via `selectionBoxView.convert(strokeBox, from: self)`). `screenshotSelection` renders the full page hierarchy (`drawHierarchy` = background + images + ink) over that rect → temp PNG → `onSelectionScreenshot` → OS share sheet. Lasso move/copy/duplicate/resize/color operate on strokes only (image layers aren't lasso-selectable yet), but the screenshot captures every object type in the region.
- **Round-2 fixes (2026-07-03, after on-device testing)**: eraser ring shrunk to `eraserRadius = 11`. **Lasso selection now keeps the freeform outline** (was collapsing to a rectangle): `selectionBoxView` is invisible (clear bg, 0 border) and only the interactive hit frame; the drawn polygon is persisted in `selectionPolygon` and re-rendered via `renderLassoOutline(_:)` (generalized from the old `updateLassoPath`), translated on move and scaled about the box origin on resize (`resizeStartPolygon`/`resizeFactor`/`resizeTransform`). **Image handles were hard to grab because their padded hit area spills outside the image bounds** and the parent clipped it — fixed by `ImageLayerView.hitTest` explicitly claiming near-handle touches before `super.hitTest` (handle pad also bumped to −22). **Pull-to-add now actually creates a page**: threshold lowered 260→120 (260 was unreachable via a bottom rubber-band), `scrollView.alwaysBounceVertical = true` so a single short page can be pulled, and the short-document guard removed. **Sharpness** re-renders live during the pinch (`scrollViewDidZoom` calls `updateRenderScaleForZoom(throttleStep: 0.5)`, cap raised 6→8, `setRenderScale` also sets `layer.contentsScale` + `setNeedsDisplay`) — NOTE the PDF background is a rasterized PNG, so it can only sharpen up to its own DPI; deep zoom on imported PDFs stays soft until/unless the page is re-rasterized at higher DPI on zoom (not done). **Eraser auto-reverts to pen** when a stroke lifts: `HnotePageView.handleEraserPan` `.ended` → `onEraserStrokeEnded` → Ground `onRequestPenTool` EventDispatcher (registered in `TwozeroPencilkitModule` Events + `HnoteGroundView.tsx` prop) → `HnoteEngine.native.tsx` `setTool('pen')`. Native never flips `currentTool` itself (RN owns tool state / toolbar highlight), so the switch round-trips through RN. Original first-pass details below.
- **Gesture/UI polish pass (2026-07-03, plan `2026-07-02-hnote-gesture-ui-fixes.md`)**: (1) **Undo is two-finger double-tap ONLY** — the old Ground-level single-finger double-tap undo was removed (too easy to fire accidentally); the per-page two-finger recognizer in `HnotePageView.setupUndoGesture` is the only path. (2) **Eraser shows a boundary ring**: `eraserCursorLayer` (a `CAShapeLayer` on `eraserOverlay`) tracks the tip in `handleEraserPan`, sized to the shared `eraserRadius` (18pt) property that also drives the `eraseStrokes` hit-test — one constant so visual and collision can't drift. (3) **Lasso menu is now a horizontal floating `UIEditMenuInteraction`** (iOS 16+; deploy target is 16.4) auto-presented above the selection on loop close (and on box tap), replacing the old vertical `UIAlertController` action sheet. Items: Cut / Copy / Delete(destructive/red) / Duplicate / Resize / Color(submenu) / Take Screenshot / Deselect. Duplicate clones strokes +20,+20; Color rebuilds each `PKStroke.ink = PKInk(inkType, color:)`; Resize reveals a bottom-right grip on the selection box and `handleSelectionResizePan` scales selected strokes about the box origin (live-rebuilds the drawing per frame, one undo step on end). (4) **Pull-to-add-page has a two-phase visual**: `pullToAddContainer` (icon + label) sits BEHIND the transparent scroll view, revealed by the overscroll pull; `updatePullToAddAffordance(pull:)` (called from `checkOverscrollCreatePage`) flips outline-arrow "Pull to Add Page" → filled-blue "Release to Add Page" at the same `overscrollCreatePageThreshold` (260pt) that fires `onRequestCreatePage`, with a one-shot spring + haptic on arming. (5) **Page manager grid drag-select** (`src/pageManager/PageManagerModal.tsx`, RN not Swift): a `PanResponder` claims horizontal-dominant drags while in Select mode (vertical scroll still flows to the FlatList), toggling each thumbnail the finger crosses once per drag via window-rect hit-testing (`cellRects` populated on layout + re-measured on scroll). Image-handle hit padding (`HandleView.point(inside:)` −16 inset) and crisp-zoom (`setRenderScale`) were already present and untouched.
- **Round-4 fixes (2026-07-04, plan `2026-07-04-hnote-canvas-5-bug-fixes.md`)**: (1) **Strokes preload natively** — page drawings load as part of the `pages` prop, not via an imperative RN `loadDrawingFromFile` call. `HnotePageRecord` gained `@Field var drawingUrl: String = ""` (empty-string sentinel like `backgroundUrl`; RN coerces `?? ''` in `HnoteGroundView.tsx`'s `nativePages`), `HnotePageView.setDrawingUrl` decodes off-thread and applies into an EMPTY canvas — immediately if bounds are non-zero, else parked in `pendingDrawing` and applied in `layoutSubviews` (PencilKit won't render a `.drawing` set before layout). The old no-dep `useEffect` + `loadedPageIds` ref in `HnoteEngine.native.tsx` (raced page-view creation) were deleted. (2) **Crisp zoom = bake into layout on release AND scale the drawing coordinates, NOT `contentScaleFactor`** — Apple Dev Forums (threads 698317, 748940) confirm bumping `contentScaleFactor`/`contentsScale` NEVER makes PencilKit re-tile, so the old `setRenderScale`/`renderScaleCap`/`updateRenderScaleForZoom` machinery was **removed entirely**. Model in `TwozeroHnoteGroundView`: `committedZoom` = zoom folded into Auto Layout (pages physically larger), `scrollView.zoomScale` = only the live in-flight pinch (fast, blurry transform). `scrollViewDidEndZooming` → `bakeZoomIntoLayout(finalScale:)`: folds finalScale into `committedZoom` (clamped minZoom…maxZoom), resets `zoomScale=1`, `updateZoomBounds()` (min/max become minZoom/committedZoom … maxZoom/committedZoom so pinches compose), rebuilds constraints (layout scales UNIFORMLY — margins+gaps ×committedZoom too), preserves the on-screen focal point. **CRITICAL GOTCHA that took several tries: enlarging the page/canvas alone makes the ink SHRINK relative to the page, because PencilKit strokes have FIXED coordinates that don't scale when the canvas bounds grow (background PDF scales via aspectFit, ink doesn't → text looks smaller as you zoom in — the exact opposite of "zoom into a photo = contents get bigger").** Fix: `HnotePageView.setDisplayScale(committedZoom)` (pushed by `pushDisplayScaleToPages` on bake + setPages) rescales `canvasView.drawing` coordinates by the same factor via `PKDrawing.transformed(using: scale)`, so the ink fills the enlarged page at correct magnified size and PencilKit re-renders those enlarged vectors at native res = crisp. Because the drawing now lives at `committedZoom×` coords, **canvas coords still equal page coords**, so ALL the eraser/lasso/selection hit-testing code stays untouched (it already assumed canvas==page space). Files stay stored at BASE (1×): every export path does `baseFromDisplay` (`÷ displayScale`), every load/preload does `applyBaseDrawing` (`× displayScale`), and `exportPreview*` divides `format.scale` by `displayScale` so thumbnails stay natural-size (pixels = naturalSize×scale regardless of zoom). `setDisplayScale` clears the undo manager (its captured drawings are in the old coord scale) and suppresses its own `canvasViewDrawingDidChange` via `suppressDrawingChange` (also suppresses load/preload → no spurious save after loading). **Undo history is lost on each zoom change — accepted tradeoff.** Focal math (subtle, got it wrong once): capture `focusInContent = scrollView.convert(bounds-center, to: contentView)` BEFORE the reset (bounds.origin == contentOffset, so bounds-center folds in the pan); after relayout set `contentOffset = scaledFocus − HALF-VIEWPORT` (`bounds.width/2`, NOT `bounds.midX` — bounds.midX double-counts the old contentOffset and flings the page, which reads as a spurious resize/jump). `contentView.width` is a swapped multiplier constraint (`= frameLayoutGuide.width × committedZoom`, rebuilt in `rebuildContentWidthConstraint`). Geometry helpers (`expectedContentSize`/`updateActivePageIfNeeded`/`scrollToPage`) bake `committedZoom` into pageWidth/gap and multiply by live `zoomScale`. Eraser counter-scale is fed ONLY the LIVE zoom (`scrollView.zoomScale`) via `pushLiveZoomToPages` — the baked zoom is in the drawing coords now, so at rest `pageZoomScale=1` and the eraser radius is a plain screen-point size. **Anti-glitch (release stutter):** the entire bake body runs inside `CATransaction.setDisableActions(true)` + `UIView.performWithoutAnimation` because `scrollViewDidEndZooming` often fires inside the zoom-bounce animation context (so constraint/offset changes would otherwise animate), and an `isBakingZoom` reentrancy guard makes `scrollViewDidZoom`/`scrollViewDidScroll` early-return during the bake (the reset `zoomScale`/`contentOffset` writes fire them reentrantly against half-updated geometry). Also, `scrollViewDidZoom` NO LONGER calls `updateContentInsetForCentering` during the live pinch — mutating `contentInset` every frame shifts the content the instant it crosses fit-to-width (inset flips >0→0) = a visible jump; centering is applied on zoom-end (bake) and on layout only. **Anti-flicker (the `PKDrawing` swap flash):** swapping `canvasView.drawing` in `setDisplayScale` makes PencilKit discard its tiles and re-render ASYNCHRONOUSLY → a 1–2 frame blank flash on every bake (zoom in AND out). Hidden by laying a `scrollView.snapshotView(afterScreenUpdates: false)` (`zoomCoverView`) OVER the scroll view just before the swap, then cross-fading it out (0.18s, 0.04s delay) after the bake commits — because the bake is visually seamless, the frozen snapshot stays aligned with the crisp result underneath, so the reveal reads as a blurry→crisp "sharpen", never a blink. (`afterScreenUpdates: false` is enough because a committed/static PencilKit drawing renders into a normal bitmap layer — Metal is only the live in-progress stroke, absent at zoom-release.) The cover is torn down INSTANTLY (`removeZoomCover`) at the start of any new gesture (`scrollViewWillBeginDragging`/`WillBeginZooming`) — a static cover left over a live pan is what reads as "the page and its contents moving separately". Edge/overscroll zooms are two-phased so nothing moves under a frozen cover: the bake holds the exact pre-bake offset (`seamlessTarget`) so the cover stays aligned while it fades (sharpen in place), THEN the offset EASES to the valid clamped rest (`settled`) — a smooth settle, never the old instant clamp jump that made the page "snap back from the edge abruptly". `needsSettle = |seamlessTarget − settled| > 0.5`; the common center zoom is seamless (`seamlessTarget == settled`, no motion, just the fade). KNOWN residual: `pushDisplayScaleToPages` rescales EVERY page's drawing synchronously on each bake (`PKDrawing.transformed`), so a very large document could drop a frame on release — defer offscreen-page rescales if that surfaces. (3) **Lasso fill transparent** — `lassoShapeLayer.fillColor = .clear` (was systemBlue 0.15); dashed border only, notes visible underneath. Fixes both in-progress and persistent selection (same layer). (4) **Lasso drag no longer turns strokes white** — a detached `PKDrawing.image(...)` renders under the ambient trait collection and dark-mode-adapts black ink → near-white (the gotcha `canvasView.overrideUserInterfaceStyle = .light` dodges for the live canvas but a standalone render does NOT inherit). New `HnotePageView.lightRendered { }` wraps the drag-preview, `copySelectionImage`, and `screenshotSelection` ink rasterizations in `UITraitCollection(userInterfaceStyle: .light).performAsCurrent`. Deselect made graceful/consistent: `commitAndClearSelection()` restores any mid-drag/resize stroke swap before clearing, blank-area FINGER taps (`handlePageTap`) clear the lasso too (not just images), AND a PENCIL tap outside the selection clears it via a dedicated pencil-only `UITapGestureRecognizer` on `lassoOverlay` (`handleLassoOverlayTap`) — the lasso PAN only fires on a drag, so a pure pencil tap was previously ignored and left the selection stuck; taps ON the box hit `selectionBoxView` (above the overlay) instead and re-present the menu. (5) **Pull-to-add-page requires finger LIFT** — `checkOverscrollCreatePage` now only ARMS (`pullArmedForCreate = pull >= threshold`); `onRequestCreatePage` fires in the new `scrollViewDidEndDragging(_:willDecelerate:)` (the finger-lift event) only if still armed, so pulling past then swiping back up before releasing cancels it (was firing immediately on threshold cross mid-drag).

## Environment Variables
| Var | Notes |
|-----|-------|
| `DATABASE_URL` | postgres:// URL |
| `S3_ENDPOINT` | e.g. `http://minio:9000` |
| `S3_ACCESS_KEY` | MinIO access key |
| `S3_SECRET_KEY` | MinIO secret key |
| `S3_BUCKET` | single bucket name |
| `ENCRYPTION_KEY` | 64 hex chars (32 bytes) — validated at boot |
| `PORT` | default `8080` |

## MinIO Key Prefixes
| Prefix | Content |
|--------|---------|
| `hnotes/{id}/drawing` | Raw PKDrawing binary |
| `hnotes/{id}/preview.png` | PNG rendered on-device |
| `files/{id}/original.{ext}` | Uploaded file |
| `files/{id}/thumbnail.png` | PDF thumbnail (pdftoppm) |
> Note: clients receive stable proxy URLs (`/api/files/{id}/content`), not these keys directly — see "Stable file proxy URLs" decision above.
| `email-attachments/{id}/{filename}` | Email attachment |

## Local Dev Architecture

- **Postgres + MinIO** live permanently on home server at `10.0.0.171` — never run locally on this dev machine
- **Backend** (`cmd/api/main.go`) can run either:
  - **Locally** (`go run ./cmd/api/main.go` from `backend/`) — reads `backend/.env`, connects via SSH tunnel to DB + S3, serves on `localhost:8080`
  - **Deployed** (Dokploy auto-deploys on `main` push) — serves at `https://twozero-api.wq0x2e82a.com`, connects directly to `10.0.0.171` via docker network
- **Desktop frontend** (`VITE_API_URL`) switches targets via `.env` files:
  - `desktop/.env` → production API (`https://twozero-api.wq0x2e82a.com`) — used when running against deployed backend
  - `desktop/.env.example` → local API (`http://localhost:8080`) — copy to `.env` when testing local backend
- **Rule**: DB and S3 always point to `10.0.0.171` regardless of where the backend runs. Never spin up local Postgres or MinIO.

## Local Dev Session (SSH Tunnel)

Postgres and MinIO are bound to `127.0.0.1` on the server (`docker-compose.yml` ports: `127.0.0.1:5432:5432` and `127.0.0.1:9000:9000`). Access locally via SSH tunnel through Cloudflare Access using project-specific local ports to avoid conflicts with other projects.

| Service | Server port | Local tunnel port |
|---------|-------------|-------------------|
| Postgres | 5432 | **15432** |
| MinIO | 9000 | **19000** |

**SSH config** (`~/.ssh/config`) — already configured:
```
Host ssh.wq0x2e82a.com
    HostName ssh.wq0x2e82a.com
    User wabarurse
    IdentityFile ~/.ssh/wq0x2e82a
    ProxyCommand /opt/homebrew/bin/cloudflared access ssh --hostname %h
```

**Start a local dev session (`backend/Makefile`):**
```bash
# Terminal 1 — keep open (browser opens for Cloudflare 2FA on first connect)
make tunnel

# Terminal 2
make run
```

`backend/.env` uses `localhost:15432` and `localhost:19000`. Deployed Dokploy env vars use `10.0.0.171` directly (set in Dokploy Environment tab, not this file).

## Phase Status
- [x] Phase 1 — Infrastructure ✅ COMPLETE (deployed Jun 11 2026)
- [ ] Phase 2 — Notes + HNotes
- [ ] Phase 3 — Todos, Events, Habits
- [x] Phase 4a — Files: Backend ✅ COMPLETE (Jun 19 2026) — `internal/files/` CRUD + upload, PDF thumbnails via pdftoppm
- [ ] Phase 4b/4c — Files: Desktop/Mobile
- [x] Phase 5a — Connections: Google OAuth (Calendar + Tasks) + Desktop Settings page ✅ COMPLETE (Jun 19 2026) — `internal/connections/`, `desktop/src/renderer/src/features/settings/`
- [ ] Phase 5b — Sync: Worker (actually polling Calendar/Tasks with the tokens from 5a)
- [ ] Phase 6 — MCP Server (future)
- [ ] Phase 7 — Email (future)

## Deployment (Dokploy)
- Platform: Dokploy on Ubuntu server
- Compose path: `./backend/docker-compose.yml`
- Repo: `wabarurse/twozero2`, branch `main`
- API URL: `https://twozero-api.wq0x2e82a.com`
- MinIO console: `https://twozero-s3.wq0x2e82a.com` (port 9001)
- Postgres: internal only — access via `make tunnel` (SSH through Cloudflare Access, forwards to localhost:15432)
- MinIO: internal only — access via `make tunnel` (forwards to localhost:19000)
- Worker: internal only — no HTTP, no domain
- All env vars set in Dokploy Environment tab (not committed to repo)
- Traefik: Dokploy's built-in `dokploy-traefik` handles routing — no Traefik service in our compose
- `twozero-api` auto-runs migrations on startup before serving traffic
- `twozero-worker` does NOT run migrations (avoids race)

## Deployment Lessons
- Go version in Dockerfile must match `go` directive in `go.mod` (was 1.23 vs 1.26.4 — caused `go mod download` failure)
- `DATABASE_URL` db name must exactly match `POSTGRES_DB` env var
- Do not add manual Traefik labels to compose services — Dokploy Domains tab manages routing via file provider
- Do not expose postgres via a domain — SSH tunnel only
- Worker has no HTTP port and needs no domain entry

## Key File Locations
- Migrations: `internal/shared/migrations/`
- Shared libs: `internal/shared/` (db, storage, crypto, apierror, handler, config, migrate)
- Feature packages: `internal/{notes,hnotes,todos,events,habits,files,emails,connections,categories,subcategories}/`
- API binary: `cmd/api/main.go`
- Worker binary: `cmd/worker/main.go`

## API Response Envelope
```json
{ "data": { ... } }   // success single
{ "data": [ ... ] }   // success list
{ "code": "NOT_FOUND", "message": "..." }  // error
```

## Error Codes
`NOT_FOUND` | `VALIDATION` | `CONFLICT` | `INTERNAL`
