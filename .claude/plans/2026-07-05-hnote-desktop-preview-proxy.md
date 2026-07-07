# 2026-07-05 — Fix desktop hnote preview (403 broken image)

## Root cause (confirmed)
- Desktop `HnoteEngine.tsx` renders `<img src={page.previewUrl}>`.
- `hnotes` builds `previewUrl`/`drawingUrl`/`backgroundUrl`/image `url` with `storage.PublicURL()` → a
  direct **unsigned** MinIO URL (`http://10.0.0.74:19000/twozero2/...`).
- That URL returns **HTTP 403 AccessDenied** — the bucket has no public-read policy.
- The `files` feature already avoids this by proxying bytes through the API
  (`{apiBaseURL}/api/files/{id}/content` → `GetObject`). `hnotes` was never migrated.
- Same 403 also breaks mobile fresh-device hydration (`hydrate.ts` downloads these URLs).
- The "empty space / faint right sidebar" on desktop is a downstream artifact of the collapsed
  broken image + scrollbar gutter — no real extra pane exists. Verify it's gone after the fix.

## Plan

1. Backend: add byte-serving capability to the hnotes service
   1. Add `GetObject(ctx, key) ([]byte, string, error)` to the hnotes `Storage` interface
      (already implemented on `*shared.Storage`).
   2. Add `apiBaseURL string` field to `service` and a param to `NewService(repo, storage, apiBaseURL)`.
   3. Add service methods that resolve id → canonical key → `GetObject`:
      `CoverPreviewBytes(ctx, hnoteID)` (reads the hnote row's `preview_key`),
      `PageBlobBytes(ctx, hnoteID, pageID, kind)` (kind ∈ drawing/preview/background),
      `PageImageBytes(ctx, hnoteID, pageID, imageID)`.

2. Backend: switch URL construction from direct MinIO to API-proxy URLs
   1. In `toDTO` (Hnote cover): `previewUrl = {apiBaseURL}/api/hnotes/{id}/preview` when `preview_key` set.
   2. In page `toDTO`: `drawingUrl/previewUrl/backgroundUrl = {apiBaseURL}/api/hnotes/{id}/pages/{pageId}/blobs/{kind}`.
   3. Image layer `toPageImageDTO`: `url = {apiBaseURL}/api/hnotes/{id}/pages/{pageId}/blobs/images/{imageId}`.
   4. Keep the canonical key builders (`previewKey`, `drawingKey`, etc.) as the single source of truth.

3. Backend: add GET serve routes (mirror `files.serveContent`)
   1. `GET /hnotes/{id}/preview` → `CoverPreviewBytes`, `Content-Type: image/png`.
   2. `GET /hnotes/{id}/pages/{pageId}/blobs/{kind}` → `PageBlobBytes` (validate kind against `blobKinds`).
   3. `GET /hnotes/{id}/pages/{pageId}/blobs/images/{imageId}` → `PageImageBytes`, `image/png`.
   4. `Cache-Control: private, max-age=300` on all (matches `files`).

4. Backend: wire `apiBaseURL` in `cmd/api/main.go`
   1. `hnotes.NewService(hnotes.NewRepository(pool), store, cfg.APIPublicBaseURL)` — same source `files` uses.

5. Frontend: no change needed
   1. `HnoteEngine.tsx` already renders `previewUrl`; only the URL's origin changes.
   2. Update the stale comment in `useHnotes.ts` ("24h presigned MinIO URL") to reflect the API proxy.

6. Verify
   1. `go build ./...` in `backend`, rebuild/restart the running API.
   2. `curl` the new `/api/hnotes/{id}/preview` → expect HTTP 200 `image/png`.
   3. Launch the desktop app, open the hnote, confirm the page image renders and the right-side
      empty-space/sidebar artifact is gone.
