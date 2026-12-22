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

## Folders (owner 2026-12-21: one script; branch rebased onto ink-folders #177, contract in docs/ink-folders.md)
- The script creates the Goodnotes folder tree and puts each notebook in its folder. Folders = the path under the export root (folder holding `.goodnotesmeta`, found in the folder
  given and its parents; none: the folder given is the first folder), plus the folders `.goodnotesmeta` lists (empty ones). Notebook title = the file name only. Rule: `paths.ts`, `folders.ts`.
- Folder id = v5 of the normalized (NFC, case-folded) path, so reruns reuse it. Resolution per folder, parents first: its id is on the server -> reuse as it is (an owner's rename or move is kept,
  nothing pushed); else a live same-name sibling under the same parent -> reuse it (children go inside); else deleted on the server -> not recreated (its notebooks go to the folder above); else create
  (one push, parents before children, before any notebook).
- editedAt never comes from the clock: a folder is always `FOLDER_EDITED_AT` (a fixed instant), a notebook is the Goodnotes document's own time. A rerun therefore cannot undo a rename or move
  (an unchanged folder is a server no-op; a changed one wins over our older time). A notebook whose title or folder differs on the server is "exists, different: title, folder" and skipped;
  `--update` rewrites title and folder (that is how the earlier path-title notebooks move into their folders); one edited or moved on a device since needs `--overwrite-device-edits` too.
- Dry run prints the folder tree (new / already there, notebooks per folder); the view adds a folders bar and summary line; the read-back at the end checks folders and notebooks.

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

## What the decoder reads now (2026-12-22, from a dry run over 412 of the owner's notebooks that showed visible ink "left out")
- Omitted proto3 zeros: a colour `{ 4: 1.0 }` is black, a point at x = 0 has no field 1. Every colour, line point and page colour now reads a missing component as 0 (4,314 black strokes of two cheat sheets had been dropped).
- Strokes in a second command set (4, 5: extra pen floats), class 4 path strokes (commands 0-3, header diameter or per-node radius), the highlighter (shape layout with commands), polylines, rectangles
  (centre + size), circles (centre, radii, turn): all converted to ravenink strokes. Rotated pictures (frame 3 holds the size before the turn and the turn). Pictures whose descriptor was edited
  (extra fields 6, 7, 11, 12, 13) are read: that descriptor was taken for an item and the record pairing slipped, losing the picture and the item after it. A picture whose current file is not in the export
  uses the file its descriptor's field 7 names. A stretched picture is stored at its frame's proportion.
- Text boxes (field 8 of the pair's second record) are left out and reported WITH their words (ravenink has none). Outlines, view state and sync bookkeeping (event kinds 33, 34, 55, 57, 59, 62, 65, 106, 140) are
  named in the report as not content and are no longer counted as left out; their times no longer move a notebook's dates. Unknown records on a trashed page are not counted as lost.
- Left out and counted now: text boxes only.
