# Local-first hnotes engine + feature completion

## Context

The hnotes engine (`shared/hnoteEngine`, the GoodNotes-5-clone brain) currently pushes every edit to the server in near-real-time: each stroke change triggers a 1.5s-debounced export of the **entire PKDrawing + preview PNG**, multipart-uploaded to the Go API → MinIO, plus a React Query invalidation/refetch. Image transforms PATCH on every gesture end. This chattiness is the suspected root cause of the bugginess and perceived slowness.

**Goal:** convert to local-first. All mobile reads/writes hit on-device expo-sqlite + file blobs immediately; the device syncs to the server on a schedule (default daily) + app foreground/background + manual "sync now". Also complete missing GoodNotes features. `<HnoteEngine hnoteId isMobile .../>` public API stays unchanged for both apps.

**User-approved decisions:**
- Single writer (one iPad), no collaboration → push-only sync + one-time hydration pull; no conflict resolution. Desktop stays server-REST view-only (previews up to a day stale — accepted).
- Add batch sync endpoints to the Go backend (+ migration).
- PDF import rasterized on-device via iOS PDFKit (no server round trip).
- Everything in one pass, implemented in phases.

**New mobile deps:** `expo-sqlite`, `expo-crypto` (UUIDs — Hermes has no `crypto.randomUUID`), `expo-sharing`. Not needed: `expo-print`, `react-native-view-shot` (native module renders PDF/screenshots directly).

**Key verified facts:**
- Server tables: `hnotes` (soft-delete), `hnote_pages` (hard-delete, `UNIQUE(hnote_id, position)` — unnamed inline in 0003, default name `hnote_pages_hnote_id_position_key`; verify on live DB), `hnote_page_images` (hard-delete). `id` columns are `uuid DEFAULT gen_random_uuid()` — client-supplied UUIDs work.
- No existing sync/cursor patterns in the backend — we establish them. Envelope/errors via `shared.Handler`/`WriteData`; storage via `shared.Storage.PutObject/PublicURL`.
- MinIO keys: `hnotes/{id}/pages/{pageId}/{drawing,preview.png,background.png,images/{imageId}.png}`.
- Dead code: `src/PencilKitView.tsx` + `ios/TwozeroPencilkitView.swift` (old single-page view).
- Wiring gaps to fix: desktop `electron.vite.config.ts` lacks an `@hnote-engine` alias (tsconfig-only); mobile babel `module-resolver` lacks `@hnote-engine` (asymmetric with notes-engine).
- Undo today = two-finger double-tap; lasso menu today = Copy/Delete/Deselect only, freehand only.

---

## Plan

1. Phase 1 — Foundation & cleanup
   1. `npx expo install expo-sqlite expo-crypto expo-sharing` in `mobile/`.
   2. New `shared/hnoteEngine/src/local/db.ts`: `openDatabaseSync('hnotes.db')`, WAL, `foreign_keys=ON`, `PRAGMA user_version` migrations. Tables (TEXT UUID PKs, ISO-8601 timestamps):
      - `hnotes(id, title, is_pinned, preview_path, created_at, updated_at, dirty)`
      - `hnote_pages(id, hnote_id FK CASCADE, position, drawing_path, preview_path, background_path, created_at, updated_at, dirty, drawing_dirty, background_dirty)` — no local UNIQUE on position; resequence in transactions.
      - `hnote_page_images(id, hnote_page_id FK CASCADE, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)`
      - `tombstones(entity CHECK IN ('hnote','page','image'), id, hnote_id, page_id, deleted_at, PK(entity,id))`
      - `sync_state(key PK, value)` — keys `hydrated`, `last_push_at`.
   3. New `src/local/blobStore.ts`: blobs as files (not SQLite BLOBs — drawings are MBs) under `FileSystem.documentDirectory + 'hnotes/'`, mirroring the MinIO key layout so sync key derivation is trivial. Helpers: `blobPath`, `writeBlob`, `deleteBlob`, `deleteDir`, `moveBlobTree`, and `fileUrl(rel, updatedAt)` appending `?v=` cache-buster (native strips query before opening).
   4. New `src/local/repo.ts`: synchronous SQLite CRUD returning the **existing DTO shapes** (`Hnote`/`HnotePage`/`HnotePageImage` from `src/types.ts`) with `file://` URIs in `previewUrl`/`drawingUrl`/`backgroundUrl`/`url` so the native view consumes them unchanged. Includes `savePageDrawing` (sets `drawing_dirty`, updates cover preview for position 0), image CRUD, and page-manager ops `duplicatePages`/`movePages`/`reorderPage` (all in `withTransactionSync`; every write bumps `updated_at`). Deletes: hard-delete row + blob files + insert tombstone. New `src/local/uuid.ts` via expo-crypto.
   5. Cleanup: delete `src/PencilKitView.tsx`, `ios/TwozeroPencilkitView.swift` + its `View(...)` block in `TwozeroPencilkitModule.swift`; add `@hnote-engine` alias to `desktop/electron.vite.config.ts` and `mobile/babel.config.js`.
2. Phase 2 — Local-first read/write on mobile (no network)
   1. New `src/hooks/useHnotes.native.ts`: same hook names/keys (`useHnotes`, `useHnote`, `useCreateHnote`, `useUpdateHnote`, `useDeleteHnote`, `useHnotePages`, `useCreateHnotePage`, `useDeleteHnotePage`) backed by `local/repo.ts`, still react-query-wrapped so `mobile/src/app/(tabs)/hnotes/index.tsx` and the engine work with minimal change. `src/hooks/useHnotes.ts` stays as-is for desktop (Metro picks `.native`, Vite picks the plain file). Drop network-only hooks from the native variant.
   2. Rewrite the save/load path in `src/HnoteEngine.native.tsx` (toolbar/UX preserved): `onDrawingChanged` → 1000ms debounce (new `LOCAL_SAVE_DEBOUNCE_MS` in `constants.ts`) → native file-based export → `repo.savePageDrawing`. Load via new `loadDrawingFromFile` (no download-to-cache). Image add/transform/delete and page create/delete → repo calls + invalidation. Keep AppState flush.
   3. Native file I/O (`ios/`): fast path `Data(contentsOf:)` for `file://` URLs in background/image loading (strip `?v=`); new view AsyncFunctions `loadDrawingFromFile(pageId, path)`, `exportDrawingToFile(pageId, path)`, `exportPreviewToFile(pageId, scale, path)` to avoid multi-MB base64 bridging; mirror in `src/HnoteGroundView.tsx` ref.
3. Phase 3 — Backend sync endpoints
   1. Migration `0008_hnotes_sync`: recreate `hnote_pages` unique constraint as `UNIQUE (hnote_id, position) DEFERRABLE INITIALLY DEFERRED` (so batch reorders/moves apply atomically). Verify live constraint name first.
   2. Blob uploads (new `internal/hnotes/sync_handler.go` + `sync_service.go`): `PUT /api/hnotes/{id}/pages/{pageId}/blobs/{kind}` (kind ∈ drawing|preview|background) and `.../blobs/images/{imageId}` — raw body → `PutObject` at the canonical key, **no DB writes**, no existence checks (manifest comes after). Blobs-first-then-manifest protocol: individually retryable, idempotent, orphans harmless (deterministic keys, overwritten on retry).
   3. `POST /api/hnotes/sync/push`: JSON manifest `{clientTime, hnotes:[{id,title,isPinned,hasPreview,createdAt,updatedAt}], pages:[{id,hnoteId,position,hasDrawing,hasPreview,hasBackground,...}], images:[{id,pageId,x,y,width,height,rotation,...}], deletes:{hnotes[],pages[],images[]}}`. One pgx transaction: upserts via `INSERT ... ON CONFLICT (id) DO UPDATE` (keys derived from `has*` flags; `hnote_id` update covers page moves; client `updated_at` trusted — single writer); hnote deletes soft, page/image deletes hard + best-effort MinIO cleanup after commit; idempotent (ignore missing rows). Repo gains tx-based upsert/delete methods.
   4. `GET /api/hnotes/sync/snapshot`: full tree (hnotes → pages → images) with blob URLs, reusing existing `toDTO`/`pagesToDTOs`/`PublicURL`. No pagination (personal dataset).
4. Phase 4 — Mobile sync engine (`shared/hnoteEngine/src/sync/`)
   1. `hydrate.ts`: on first launch (`sync_state.hydrated` unset) fetch snapshot, download all blobs (concurrency ~4) into the blob store, insert rows with `dirty=0`. Per-hnote resumable; blocking spinner on the list until hydrated (fast path when server is empty).
   2. `push.ts`: snapshot dirty sets (`dirty=1 OR *_dirty=1` + tombstones) → upload dirty blobs via PUT endpoints → POST manifest → on success clear dirty flags **only where `updated_at` still equals the snapshot value** (edits during sync stay dirty), delete pushed tombstones, set `last_push_at`. Single-flight guard; any failure leaves state dirty for retry.
   3. `scheduler.ts` + `useSync.ts` (`useSyncNow`, `useSyncStatus`; no-op desktop stub via platform extension): AppState listener — on `active` push if >24h since `last_push_at`; on `background` fire-and-forget push. **No BGTaskScheduler** — iOS background scheduling is unreliable and buys nothing (data is durable locally; foreground rule catches up). Install in `mobile/src/app/_layout.tsx`.
   4. UI: "Sync now" button + last-synced label on `mobile/src/app/(tabs)/hnotes/index.tsx`; sync/dirty indicator in the engine toolbar.
5. Phase 5 — Native features (`ios/HnotePageView.swift`, `TwozeroHnoteGroundView.swift`, module)
   1. On-device PDF import: module-level `AsyncFunction("rasterizePdf")` (PDFKit, render pages → PNGs in a dir, return paths) on a background queue; JS wrapper in new `src/nativeModule.ts`; engine flow: DocumentPicker → rasterize → `repo.createPage` per page with `background.png` blob (`background_dirty=1`).
   2. Lasso menu → **Cut, Copy, Delete, Screenshot, Deselect**. Cut = copy + undo-registered delete. Screenshot = `UIGraphicsImageRenderer` over the selection rect (background + images + strokes), PNG to tmp, new event `onSelectionScreenshot {pageId, path}` → JS calls `Sharing.shareAsync(path)` (avoids presenting UIActivityViewController from Swift).
   3. Rectangular selection: `tool` gains `"lassoRect"`; same pan pipeline, 4-corner polygon, reuse existing hit-test. Toolbar toggle in the engine.
   4. Finger double-tap undo: single-finger double-tap recognizer on the scroll view, `allowedTouchTypes` direct-only, undoes on the active page; keep the two-finger gesture as fallback; don't add failure requirements to the draw gesture (latency).
6. Phase 6 — Page manager + PDF export
   1. New `src/pageManager/PageManagerModal.tsx` + `PageThumb.tsx` (RN Modal, opened from a toolbar grid icon): FlatList grid of local `preview_path` thumbnails; tap → `scrollToPage`; multi-select mode with actions **Add / Duplicate / Move to… (local document list) / Export (selected → PDF → share) / Delete**. All via repo ops → dirty flags make them sync automatically.
   2. Whole-document export: module-level `AsyncFunction("exportPagesToPdf")` — `UIGraphicsPDFRenderer` (612×792), per page composite background (aspect-fill) + image layers (normalized→points with rotation) + `PKDrawing(data:).image(...)`; resolve output path → `Sharing.shareAsync`. (Not expo-print: HTML/WKWebView detour loses fidelity and duplicates layout math.) Export button also in main toolbar.
7. Phase 7 — Cleanup & docs
   1. Optionally remove now-unused server `import-pdf` (pdftoppm) and per-entity write endpoints once mobile is fully migrated (keep read endpoints for desktop + snapshot).
   2. Update `.claude/memory-bank.md` with the new architecture; copy this plan to `<CWD>/.claude/plans/2026-07-01-hnotes-local-first.md`.

## Verification

1. Phase gates: `cd mobile && npm run typecheck`; `cd desktop && npm run typecheck && npm run dev` (hnotes list renders → alias fix works); `cd backend && go build ./... && go vet ./... && go test ./...`; `npx expo run:ios` after Swift changes.
2. Local-first (Phase 2): on iPad simulator in airplane mode — create notebook, draw, add image, kill + relaunch → everything persists; desktop unaffected.
3. Sync (Phases 3–4): run local backend (`make tunnel` + `make run`); curl a blob PUT + manifest push + `GET /api/hnotes/sync/snapshot | jq`; confirm a two-page position swap in one manifest succeeds (deferred constraint). Fresh app install → hydration restores drawings. Draw → "Sync now" → desktop preview updates. Airplane-mode push fails gracefully and retries.
4. Features (Phases 5–6): manual on-device — PDF import offline, rect + freehand lasso with cut/copy/delete/screenshot→share, finger double-tap undo (finger vs pencil), page manager duplicate/move/export/delete; moved pages appear under the target hnote on desktop after sync.

## Risks

- Constraint name in 0008 must match live DB (default `hnote_pages_hnote_id_position_key`).
- Hydration time for large libraries (mitigated: concurrency + per-hnote resume).
- Client clock skew shows odd `updated_at` on desktop (accepted — single writer).
- Finger double-tap may false-trigger undo while finger-drawing (two-finger fallback kept; `drawingPolicy` toggle possible later).
- Background change detection depends on the `?v=` cache-buster convention being respected wherever backgrounds are rewritten.
