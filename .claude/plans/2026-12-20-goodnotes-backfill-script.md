---
id: goodnotes-backfill-script
date: 2026-12-20
status: PR 11 (#160, draft, never merged, "DO NOT MERGE"): a one-time script that puts a folder of .goodnotes files into raven ink through the private API. Replaces the 2026-12-14 Go/direct-database version.
builds_on: [ink-goodnotes-import, tailnet-private-api]
---

# Goodnotes backfill script (revived 2026-12-20)

Owner: "a script you point at a folder of .goodnotes files ... fills the raven db so the notebooks show up in ravenink", "the tui is just the ui for the script that's running ... progress
bars and failures", "just import the path as the name, so when we add folders, we can backfill them into folders easily". Sample: `/Users/wabarurse/Downloads/math117`, 37 files, 183 MB,
nested folders, a `.goodnotesmeta` folder list.

## What stayed, what went
- Kept: the Mac converter (`mobile/ink/Sources/GoodnotesImport`: `ImportCommand`, `ImportRunner`, `BackfillMetadata`, executable `ravenink-goodnotes-import`). New: `--title` (names the notebook;
  the id never depends on it), `BackfillMetadata` v2 with `stats` (strokes, pictures, PDF pages and files, left-out records) for the report, `ConversionOptions.strict`.
- Dropped: `backend/cmd/inkbackfill` and `backend/internal/inkbackfill` (wrote Postgres + MinIO directly through the service, with a migration check and a local-only guard). The private
  API already has everything it did: `PUT /api/inknotes/{id}/blobs/...` (hash-checked, no database), `POST /api/inknotes/sync/push` (last-writer-wins with `baseRevision`), `GET /api/inknotes/sync/pull`.
  Going through it means the row is exactly what a device's sync makes, no database or storage credentials leave the server, and nothing in `backend/` changes. Nothing is kept that needs `go test`.
- Script: `mobile/ink/scripts/goodnotes-backfill/` (Bun + TypeScript, zod on every outside value, its own `bun run check`). See its README for usage, the title rule (`notebookTitle`, ` / `), and re-running.

## Behaviour
- Dry run is the default: converts everything, reads the server (one GET), writes nothing. `--apply` uploads each notebook's files first, then pushes the notebook, then reads the server back.
- The server is an argument (`--server`), default the tailnet URL. No token (the tailnet is the access control).
- Same ids as the in-app import (v5 of the Goodnotes ids): a rerun skips what is on the server; `--update` replaces different ones (and revives deleted ones); `--overwrite-device-edits` also replaces
  ones edited on a device after the file. The same document twice in one run is written once.
- One failing notebook (convert, upload, push, verify) never stops the others; exit 1 if any failed.

## Decoder fix found by the sample
math117's exams are documents made from an imported PDF. Their papers name the file through `index.attachments.pb` (attachment id -> `attachments/<file>`, the id is not the file name) and
their paper field 5 is the 1-based PDF page. Before, such a page came in on plain paper (the PDF dropped, "attachment is not in the file"), every page. Now: the file is found through the index and
field 5 picks the page (the PDF page's size agrees with the Goodnotes page ratio). Field 6 other than 1 is still left out and reported. This is the in-app import's decoder too.

## Proof (local, throwaway docker-compose.dev.yml stack, API with two doors on loopback)
Dry run, apply and rerun of the whole math117 sample (37 notebooks, 340 pages, 136,133 strokes, 172 pictures, 63 PDFs, 71.3 MB uploaded); rerun = 37 skipped, revision unchanged; ravenink on a
simulator clone pulled all 37 (path titles, PDF pages, ink). Never run against production.
