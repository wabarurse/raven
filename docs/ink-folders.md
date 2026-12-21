# ravenink folders: the sync contract

Folders live in the same API as ravenink's notebooks (`/api/inknotes/sync/*`, private door). One pull returns folders and notebooks under
one cursor; one push carries both. No new route. Why one endpoint: a device keeps one integer cursor, the folders and notebooks of a pull
are one consistent read (one revision sequence stamps both tables, the pull locks both in the same order), and an older build that ignores
the new fields keeps working.

## Pull: `GET /api/inknotes/sync/pull?since=<revision>` (and `/sync/snapshot`)

```json
{ "data": {
  "notebooks":      [ { "id": "…", "title": "…", "folderId": "<folder id>" | null, "revision": 812, … } ],
  "deleted":        [ { "id": "…", "revision": 790, "editedAt": "…" } ],
  "folders":        [ { "id": "…", "parentId": "<folder id>" | null, "name": "Problem Sets", "createdAt": "…", "editedAt": "…", "revision": 811 } ],
  "deletedFolders": [ { "id": "…", "revision": 805, "editedAt": "…" } ],
  "revision": 812, "serverTime": "…" } }
```

`folders` is the flat list of live folders changed after `since`; the device builds the tree. `revision` is the new cursor for both lists.
A notebook with a `folderId` that is not a known live folder is shown at the top. Deleting a folder moves its contents up in the same
transaction, so the pull delivers the tombstone and the moved notebooks and subfolders (each with a new revision) together.

## Push: `POST /api/inknotes/sync/push`

```json
{ "clientTime": "…",
  "folders":   [ { "id": "<uuid>", "parentId": "<uuid>" | null, "name": "…", "createdAt": "…", "editedAt": "…", "baseRevision": 0,
                   "deleted": false, "deleteContents": false } ],
  "notebooks": [ { "id": "…", …, "folderId": "<uuid>" | null } ] }
```

Folders are applied first, in the order given (a parent before its children), then notebooks. The answer has `results` (notebooks, as
before) and `folderResults`: `{ id, status: "applied" | "rejected", revision, conflict, server? }`.

* **Ids are the client's.** Any UUID (a v5 id derived from a path works). The server lower-cases it.
* **Idempotent.** Pushing a folder the server already has with the same `name` and `parentId` is a no-op: `applied`, the stored revision,
  nothing written, no revision spent. A client can therefore create its whole tree (parents first) with `baseRevision: 0` as often as it likes.
  A script that does (the Goodnotes backfill) must send the SAME `editedAt` on every run, derived from its source and not from the clock: once
  the owner has renamed or moved one of its folders, the stored row differs, the no-op no longer applies, and a newer `editedAt` would win and
  undo the owner's change, while an unchanged older one loses (`rejected`, nothing written).
* **Last-writer-wins** on `editedAt`, as for notebooks: `baseRevision` equal to the stored revision wins; otherwise the later `editedAt`
  wins (a tie goes to the server). A rejected push carries the winning row in `server`.
* **Rules** (a violation is a 400, nothing is applied for that folder): `name` is 1 to 200 characters after trimming, no control characters;
  `parentId` must be an existing folder; a new folder is at most at the 32nd level. A parent another device deleted meanwhile is replaced
  by the nearest folder above it that is still there.
* **A move that would make a loop or a tree deeper than 32 levels** (two devices moved folders under each other offline, and the other move
  arrived first) is not an error, since a refused push would be re-sent on every sync and stop that device for good: for a folder the server
  already has, the move loses, the folder stays where it is stored (a rename in the same push still applies), status `applied`, and `server`
  carries the stored row; the device takes it. Concurrent pushes cannot both pass the check: every folder write holds one advisory lock.
* **Sibling names are unique**, whatever the case. When a push would make a second one, the server stores it as `name 2`, `name 3` … and
  returns the stored row in `server` (status `applied`); the device takes it. (A client that wants to *reuse* an existing folder looks it up in
  its pulled list first, as the Goodnotes backfill does, and pushes that folder's id.)
* **Delete**: `deleted: true`. The folder's notebooks and subfolders go to its parent (a subfolder whose name is taken there gets a suffix).
  With `deleteContents: true` everything inside, at any depth, is deleted too, in the same transaction.
* **A notebook's `folderId`** in a push: key absent = leave the stored folder alone (builds from before folders never send it); `null` =
  the top of the library; an id = into that folder (it must exist; a deleted one resolves to the nearest folder above it, and the result's
  `folderId` says where the notebook was stored).
