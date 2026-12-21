---
id: ink-folders
date: 2026-12-20
status: PR A (ink-folders): migration 0023, folder sync in the inknotes API, ravenink's folder UI, raven-tui "folder / title". The Goodnotes backfill (#160) is rebased on this later and creates the folders from the Goodnotes paths itself (owner: one script, no separate folders backfill).
builds_on: [ink-engine, ink-goodnotes-import]
---

# ravenink folders

Owner 2026-12-20: folders in ravenink's library, "ensure the db design is optimized and fast", ravenink only (raven native is not touched). Contract: `docs/ink-folders.md`.

## Database (migration 0023, expand-only)
- `ink_folders` (client UUID, `parent_id` self FK, `name` 1-200, created / edited (device clock, LWW) / updated (trigger) / deleted, `sync_revision`), `ink_notebooks.folder_id` (NULL = top).
- ONE sequence (`ink_notebooks_sync_revision`) stamps both tables: the pull stays one integer cursor and one consistent read. The pull locks `ink_folders, ink_notebooks IN SHARE MODE` in that order; a folder delete (folders row locks, then its notebooks) and a notebook push (folder row share-locked before the notebook's) take them in the same order, so nothing deadlocks (tested under concurrency).
- Indexes: `ink_folders_sync_revision_idx` (pull + MAX), `ink_folders_sibling_name_uniq` UNIQUE (parent_id, lower(name)) NULLS NOT DISTINCT WHERE live (the sibling rule, and the children listing / re-parenting / subtree walk: a separate parent index would be a second copy of the same rows, so none), `ink_notebooks_folder_idx` partial (live and in a folder). EXPLAIN ANALYZE on 5k notebooks + 500 folders is in the PR.
- No recursive query on a read. On write only: the way up from the parent (cycle, depth 32), the height of the moved subtree, the subtree of a delete-with-contents.

## Rules chosen where the brief left a choice
- Sibling name taken (two offline devices): the server stores `name 2` and answers with the stored row, so sync never wedges; the app itself refuses a taken name with an alert.
- A push into a folder another device deleted: it lands in the nearest folder above that is still there (the result says where).
- Idempotent: the same name + parent again writes nothing and spends no revision.
- A notebook move is a notebook edit (edited_at, LWW) but downloads nothing on the other device (`SyncEngine.contentMatches`: same files = metadata only).
- Orphans (folder purged / not pulled yet) are shown at the top: a half-synced library never hides a notebook.
