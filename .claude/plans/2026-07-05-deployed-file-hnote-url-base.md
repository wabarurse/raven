# 2026-07-05 — Fix localhost file/hnote URLs on deployed server

## Problem
File embeds (images/PDFs) and hnote blobs render/download from
`http://localhost:8080/api/...` on the deployed frontend, breaking on
`https://twozero-api.wq0x2e82a.com`.

## Root cause
1. `twozero-api` service in `backend/docker-compose.yml` never passes
   `API_PUBLIC_BASE_URL`, so on the server it defaults to
   `http://localhost:8080` (`backend/internal/shared/config.go:88`). Both
   `files.toDTO` and `hnotes.service` build absolute URLs from this.
2. `fileEmbedExtension.ts` bakes the server's absolute `file.url` into note
   markdown at upload time. The shared `resolveFileUrl` (`fileUrls.ts`) heals
   cross-env proxy URLs at render, but `fileEmbedPreviewExtension.ts` uses its
   own limited copy that only rewrites legacy MinIO URLs, letting
   `localhost:8080/api/files/...` pass through.

hnote URLs regenerate fresh each `/sync/snapshot`, so #1 fully fixes
hnoteEngine. Notes need both #1 (new uploads) and #2 (existing markdown).

## Steps
1. Add `API_PUBLIC_BASE_URL: ${API_PUBLIC_BASE_URL:-}` to `twozero-api` env in
   `backend/docker-compose.yml`. User sets value in Dokploy + redeploys.
2. `fileEmbedPreviewExtension.ts`: remove local `resolveFileUrl`/`MINIO_FILE_RE`,
   import shared `resolveFileUrl` from `./fileUrls`, call
   `resolveFileUrl(url, baseUrl)`.
3. Verify typecheck/build.
