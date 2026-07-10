# 2026-07-10 — Local-First + Cloud Sync for Notes, HNotes & Embedded Files

## Goal
Reroute **notes**, **hnotes**, and the **files embedded within them** to a strict Local-First + Cloud Sync
architecture on **both desktop (Electron) and mobile (Expo)**. UI reads/writes local SQLite only (instant, no
spinners); a background worker does **delta pull** (`updated_at > last_synced_at`) and **push** (LWW on
`updated_at`). Subtle "pushing/pulling from cloud" status only. Todos/events/habits/links stay on network for now.

## Scope decisions (confirmed)
- **Tables:** `notes`, `files` get a brand-new generic bidirectional sync. `hnotes` already have a local-first
  engine — upgrade it from push-only to **bidirectional** (add delta pull) so desktop stops being view-only.
- **Deletes:** reuse existing `deleted_at TIMESTAMPTZ`. Local SQLite stores `is_deleted` boolean;
  the wire/derive maps `is_deleted := deleted_at IS NOT NULL`. No new server delete columns.
- **Code sharing:** one framework-agnostic `/shared/syncEngine/` + thin per-platform SQLite adapter
  (expo-sqlite on mobile, better-sqlite3-over-IPC on desktop).
- **Timestamps:** client-authored `updated_at`; sync-push endpoints write it verbatim and apply LWW
  (skip incoming rows whose `updated_at <=` stored). The `BEFORE UPDATE` trigger stays only for legacy
  direct REST writes to non-synced tables.

## Schema validation (requirement #3)
All three tables already have client-generatable `UUID` ids, `updated_at`, and a soft-delete signal
(`deleted_at`). No migration needed for id/updated_at/deleted_at. New migration only adds sync-support
indexes (`updated_at` btree per table for cheap delta pulls).

---

## 1. Backend — generic delta sync endpoints (Go)
   1. Migration `0010_sync_indexes`: `CREATE INDEX ... ON notes(updated_at)`, same for `files`, `hnotes`.
   2. New `internal/sync/` package with two endpoints, entity-generic:
      1. `GET /api/sync/pull?since=<rfc3339>&entities=notes,files,hnotes` → per-entity arrays of rows changed
         where `updated_at > since` **including** soft-deleted rows (so clients can hide/remove them), plus
         `serverTime` for the client to store as the next `since` cursor.
      2. `POST /api/sync/push` → batched upserts per entity; each row carries client `updated_at`. Server
         applies **LWW**: `INSERT ... ON CONFLICT (id) DO UPDATE ... WHERE excluded.updated_at > <table>.updated_at`,
         writing `updated_at`/`deleted_at` verbatim (trigger bypassed via `SET LOCAL` session flag or a
         dedicated repo path that doesn't fire it). Returns `serverTime` + any rows the server rejected/won so
         the client can reconcile.
   3. Files: pull returns the stable proxy `url`/`thumbnailUrl` (already implemented) so clients can download
      blobs; push for files covers metadata + soft-delete (blob bytes still go through existing upload path).
   4. HNotes: add `GET /api/hnotes/sync/pull?since=` (delta) beside the existing full `snapshot`; keep the
      existing full-manifest push (it already carries client timestamps) but make server apply LWW per row.

## 2. Shared sync engine — `/shared/syncEngine/`
   1. `db/adapter.ts` — async `SqlAdapter` interface (`exec`, `all`, `run`, `transaction`). This is the common
      denominator: mobile wraps sync expo-sqlite in resolved promises; desktop calls async IPC.
   2. `db/schema.ts` — versioned migrations for local mirror tables: `notes`, `files`, plus a shared
      `sync_state(key,value)` cursor table. Each mirror table has `id, ...cols, created_at, updated_at,
      is_deleted, dirty`.
   3. `blobStore.ts` (interface) — local blob cache for embedded files: `put/get/uri/has`. Platform impls:
      mobile = expo-file-system under `documentDirectory/files/`; desktop = `userData/blobs/files/` via main.
   4. `pull.ts` — delta worker: read cursor from `sync_state`, `GET /api/sync/pull?since=cursor`, upsert rows
      into local (LWW vs local `dirty` rows: a locally-dirty row is NOT overwritten by pull), download new/
      changed file blobs into the blob store, remove/hide `is_deleted` rows, advance cursor to `serverTime`.
   5. `push.ts` — outbox worker: select `dirty=1` rows + tombstones, upload dirty file blobs, `POST
      /api/sync/push`, then clear `dirty` only on rows whose `updated_at` is unchanged since the snapshot
      (same safe-clear pattern as the hnote engine). Single-flight guard.
   6. `scheduler.ts` — bidirectional version of the hnote scheduler: on foreground pull→push, on background
      push, on local write debounce-push; exposes `useSyncStatus()` → `'idle' | 'pulling' | 'pushing'` for the
      subtle status pill. Desktop uses interval + focus events instead of RN AppState.
   7. `repo.ts` — local CRUD used by the hooks: every create/update stamps `updated_at = now()`, sets `dirty=1`,
      then kicks the push scheduler. Delete = set `is_deleted=1, updated_at=now(), dirty=1` (soft) + kick.

## 3. Desktop — SQLite in Electron main + IPC bridge
   1. Add `better-sqlite3` dependency; wire `@electron/rebuild` (or electron-builder's native rebuild) so the
      module matches Electron 36's ABI. DB file at `app.getPath('userData')/twozero.db`.
   2. `src/main/db.ts` — open DB, run shared schema migrations, expose `sqlRun/sqlAll/sqlExec/sqlTransaction`.
   3. `src/main/blobs.ts` — blob cache under `userData/blobs/`, served to the renderer via a registered
      `twozero-blob://` custom protocol (so embedded `<img src>` works offline without file:// CSP issues).
   4. `src/main/index.ts` — register `ipcMain.handle('db:*', ...)` and `ipcMain.handle('blob:*', ...)`.
   5. `src/preload/index.ts` — `contextBridge.exposeInMainWorld('sync', { sql, blob })`; add types in
      `src/preload/index.d.ts`. Renderer's desktop `SqlAdapter`/`blobStore` impls call `window.sync.*`.

## 4. Mobile — extend local SQLite
   1. New mirror tables (`notes`, `files`, `sync_state`) — either add to a new `app.db` or extend the existing
      DB; expo-sqlite adapter + expo-file-system blob store implementing the shared interfaces.
   2. HNotes already local; just add the pull path (§1.4) into its existing scheduler.

## 5. Reroute the UI hooks (local-first, no spinners)
   1. `shared/notesEngine/hooks/useNotes.ts` + `useFiles.ts`: replace `apiFetch` query/mutation bodies with
      `syncEngine/repo` calls. `useNotes()` reads local (filtered `is_deleted=0`), mutations write local +
      mark dirty + kick push. React-query stays as the in-memory cache/subscription layer over local reads
      (invalidate on pull-applied + on local write) — no network in the query path, so zero loading spinners.
   2. Embedded file URLs: a `resolveFileUrl(id)` helper returns the local blob URI when cached, else the proxy
      URL; used by the note renderer/embeds on both platforms.
   3. Desktop hnotes: swap `useHnotes.ts` (REST) to read local SQLite so desktop can create/edit (it becomes a
      real writer via LWW instead of view-only). Update the memory-bank note that called desktop "view-only."

## 6. Status UI (requirement #2)
   1. Small non-blocking pill/text bound to `useSyncStatus()` — "Pushing to cloud…" / "Pulling from cloud…",
      auto-hides on idle. Placed in desktop Sidebar and mobile tab header. No spinners on any data view.

## 7. Providers / wiring
   1. Install the scheduler once at each app root: desktop `App.tsx`, mobile `app/_layout.tsx`.
   2. First-run hydration: reuse the pull worker with `since=epoch` to fill an empty local DB.

## 8. Verify & docs
   1. Typecheck desktop (`tsconfig.web.json` + `tsconfig.node.json`) and mobile; lint both.
   2. Manual end-to-end via /verify: create a note offline on desktop → appears locally instantly → push →
      pull on mobile shows it; edit same note on both → LWW keeps latest `updated_at`; soft-delete propagates.
   3. Update `.claude/memory-bank.md` with a "Notes/Files local-first (bidirectional LWW)" decision block and
      the new sync endpoints, mirroring the existing hnote entry.

## Implementation status (2026-07-10)
- **Done + verified at compile/typecheck level**: backend `internal/sync/` + migration `0010` (`go build`/`vet` clean); shared engine in `shared/notesEngine/` (`local/adapter,schema,repo`, `sync/{wire,status,pull,push,scheduler}`, rewritten `useNotes`/`useFiles`); desktop `better-sqlite3` in main + `twozero-blob://` protocol + IPC bridge + renderer bootstrap + sidebar pill (desktop web+node tsc clean); mobile expo-sqlite/expo-file-system bindings + `_layout` gating + AppState sync + pill (mobile tsc clean except one pre-existing unrelated `NoteEmbedViews` error). Also fixed a pre-existing broken `HnoteEngineProps` import in desktop.
- **Scope landed = notes + files** (bidirectional LWW). Hnotes: delta-pull endpoint added server-side; desktop hnotes still view-only REST (PencilKit is iOS-only → desktop hnote writes would be metadata-only; deferred).
- **Not yet runtime-verified** (needs the project's SSH tunnel / a deploy, and `npx electron-rebuild -f -w better-sqlite3` for the Electron ABI): live pull/push, LWW conflict, soft-delete propagation across devices.
- **Follow-ups**: render-time rewrite of embedded proxy URLs → local blob URI for fully-offline embedded images; wire desktop hnotes onto `GET /api/hnotes/sync/pull`.

## Risks / notes
- **Clock skew** across devices can misorder LWW; acceptable for a single-user personal app, but push stamps
  `updated_at` at write time (not push time) to keep edits ordered per device.
- **better-sqlite3 native rebuild** for Electron is the main packaging risk; fallback is `node:sqlite`
  (Electron 36/Node 22) if rebuild is troublesome.
- Delivered in phases; §1–§2 (backend + shared engine) unblock everything, then desktop (§3) and mobile (§4)
  in parallel, then hooks (§5) and polish (§6–§8).
