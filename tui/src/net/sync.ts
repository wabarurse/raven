import type { SQLQueryBindings } from "bun:sqlite";
import { z } from "zod";
import { nextTitleSql } from "../engine/titles";
import { err, errorText, ok, type Result } from "../result";
import type { StoreError } from "../store/errors";
import { BlobDir, originalRel, REVISION_CURSOR, Store, thumbnailRel } from "../store/repo";
import { stableFileUrl, stableThumbnailUrl } from "../core/attachments";
import { ApiClient, apiErrorText, encodeUriComponent, isTokenRejected, type ApiError } from "./api";
import type { ErrorKind, Observer } from "./status";
import { noteToWire, PullResponse, PushResponse, type SyncFilePush, type SyncNote } from "./wire";

export type SyncError = { t: "api"; error: ApiError } | { t: "store"; error: StoreError } | { t: "missingAttachment" };

export function syncErrorKind(e: SyncError): ErrorKind {
  if (e.t !== "api") {
    return "other";
  }
  if (isTokenRejected(e.error)) {
    return "token";
  }
  return e.error.t === "network" ? "unreachable" : "other";
}

export function syncErrorText(e: SyncError): string {
  if (e.t === "api") {
    return apiErrorText(e.error);
  }
  if (e.t === "store") {
    return e.error.t === "sqlite" ? e.error.message : JSON.stringify(e.error);
  }
  return "an attachment is missing from local storage. its upload is still pending.";
}

type Op = { sql: string; params: SQLQueryBindings[] };

function flag(v: boolean): number {
  return v ? 1 : 0;
}

function sqlFail(e: unknown): SyncError {
  return { t: "store", error: { t: "sqlite", message: errorText(e) } };
}

function batch(store: Store, ops: Op[]): Result<null, SyncError> {
  try {
    store.db.transaction(() => {
      for (const op of ops) {
        store.db.prepare(op.sql).run(...op.params);
      }
    })();
    return ok(null);
  } catch (e) {
    return err(sqlFail(e));
  }
}

const DirtyNoteRow = z.object({
  id: z.string(),
  title: z.string(),
  content: z.string(),
  is_pinned: z.number(),
  is_public: z.number(),
  is_deleted: z.number(),
  created_at: z.string(),
  updated_at: z.string(),
  base_updated_at: z.string().nullable(),
});

const DirtyFileRow = z.object({
  id: z.string(),
  name: z.string(),
  ext: z.string(),
  mime_type: z.string(),
  size_bytes: z.number(),
  is_pinned: z.number(),
  is_deleted: z.number(),
  created_at: z.string(),
  updated_at: z.string(),
  blob_dirty: z.number(),
});

type DirtyNote = z.infer<typeof DirtyNoteRow>;
type DirtyFile = z.infer<typeof DirtyFileRow>;

function rows<T>(store: Store, sql: string, schema: z.ZodType<T>, params: SQLQueryBindings[] = []): Result<T[], SyncError> {
  try {
    const parsed = z.array(schema).safeParse(store.db.prepare(sql).all(...params));
    if (!parsed.success) {
      return err({ t: "store", error: { t: "sqlite", message: parsed.error.message } });
    }
    return ok(parsed.data);
  } catch (e) {
    return err(sqlFail(e));
  }
}

export function countPending(store: Store): Result<number, SyncError> {
  const r = rows(
    store,
    "SELECT (SELECT COUNT(*) FROM notes WHERE dirty = 1) + (SELECT COUNT(*) FROM files WHERE dirty = 1 OR blob_dirty = 1) AS n",
    z.object({ n: z.number() }),
  );
  if (!r.ok) {
    return r;
  }
  const first = r.data[0];
  return ok(first === undefined ? 0 : Math.max(0, first.n));
}

function localDirty(store: Store, table: "notes" | "files", id: string): Result<boolean, SyncError> {
  const r = rows(store, `SELECT dirty FROM ${table} WHERE id = ?1`, z.object({ dirty: z.number() }), [id]);
  if (!r.ok) {
    return r;
  }
  const first = r.data[0];
  return ok(first !== undefined && first.dirty === 1);
}

export function extFromUrl(url: string): string {
  const lower = url.toLowerCase();
  let from = 0;
  for (;;) {
    const found = lower.indexOf("original.", from);
    if (found < 0) {
      return "bin";
    }
    const start = found + "original.".length;
    const m = /^[a-z0-9]*/.exec(lower.slice(start));
    const ext = m === null ? "" : m[0];
    if (ext.length > 0) {
      return ext;
    }
    from = start;
  }
}

function randomUuid(): string {
  return crypto.randomUUID();
}

type Fetch = { id: string; ext: string; url: string; thumbnailUrl: string | null };

export class Engine {
  readonly api: ApiClient;
  readonly blobs: BlobDir;

  constructor(api: ApiClient, blobs: BlobDir) {
    this.api = api;
    this.blobs = blobs;
  }

  async syncNow(store: Store, observer: Observer): Promise<Result<null, SyncError>> {
    const result = await this.run(store, observer);
    if (!result.ok) {
      observer.setStatus("error", syncErrorKind(result.error));
    }
    return result;
  }

  private async run(store: Store, observer: Observer): Promise<Result<null, SyncError>> {
    const pushed = await this.push(store, observer);
    if (!pushed.ok) {
      return pushed;
    }
    const pulled = await this.pull(store, observer);
    if (!pulled.ok) {
      return pulled;
    }
    observer.markSynced(Date.now());
    const pending = countPending(store);
    if (!pending.ok) {
      return pending;
    }
    observer.setStatus(pending.data > 0 ? "pending" : "idle", null);
    return ok(null);
  }

  private bind(store: Store): Result<null, SyncError> {
    const r = store.bindSyncServer(this.api.base());
    return r.ok ? ok(null) : err({ t: "store", error: r.error });
  }

  async push(store: Store, observer: Observer): Promise<Result<boolean, SyncError>> {
    const b = this.bind(store);
    if (!b.ok) {
      return b;
    }
    const notes = rows(
      store,
      "SELECT id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at FROM notes WHERE dirty = 1",
      DirtyNoteRow,
    );
    if (!notes.ok) {
      return notes;
    }
    const files = rows(
      store,
      "SELECT id, name, ext, mime_type, size_bytes, is_pinned, is_deleted, created_at, updated_at, blob_dirty FROM files WHERE dirty = 1 OR blob_dirty = 1",
      DirtyFileRow,
    );
    if (!files.ok) {
      return files;
    }
    if (notes.data.length === 0 && files.data.length === 0) {
      return ok(false);
    }
    observer.setStatus("pushing", null);
    const result = await this.doPush(store, observer, notes.data, files.data);
    if (!result.ok) {
      observer.setStatus("error", syncErrorKind(result.error));
    }
    return result;
  }

  private async doPush(store: Store, observer: Observer, notes: DirtyNote[], files: DirtyFile[]): Promise<Result<boolean, SyncError>> {
    const base = this.api.base();
    for (const file of files) {
      if (file.blob_dirty === 1 && file.is_deleted !== 1) {
        const bytes = this.blobs.read(originalRel(file.id, file.ext));
        if (bytes === null) {
          return err({ t: "missingAttachment" });
        }
        const url = `${base}/api/sync/files/${file.id}/blob?ext=${encodeUriComponent(file.ext)}&mime=${encodeUriComponent(file.mime_type)}`;
        const up = await this.api.upload(url, bytes, file.mime_type);
        if (!up.ok) {
          return err({ t: "api", error: up.error });
        }
      }
    }
    const wireNotes: SyncNote[] = notes.map((n) => ({
      baseUpdatedAt: n.base_updated_at,
      id: n.id,
      title: n.title,
      content: n.content,
      isPinned: n.is_pinned === 1,
      isPublic: n.is_public === 1,
      isDeleted: n.is_deleted === 1,
      createdAt: n.created_at,
      updatedAt: n.updated_at,
    }));
    const wireFiles: SyncFilePush[] = files.map((f) => ({
      id: f.id,
      name: f.name,
      ext: f.ext,
      mimeType: f.mime_type,
      sizeBytes: f.size_bytes,
      hasThumbnail: f.mime_type === "application/pdf",
      isPinned: f.is_pinned === 1,
      isDeleted: f.is_deleted === 1,
      createdAt: f.created_at,
      updatedAt: f.updated_at,
    }));
    const body = JSON.stringify({ clientTime: store.nowIso(), notes: wireNotes.map(noteToWire), files: wireFiles });
    const response = await this.api.fetchJson("POST", "/api/sync/push", body, PushResponse);
    if (!response.ok) {
      return err({ t: "api", error: response.error });
    }
    const resp = response.data;
    const ops: Op[] = [];
    for (const n of notes) {
      const remote = resp.notes === null ? undefined : resp.notes.find((row) => row.id === n.id);
      if (remote === undefined) {
        ops.push({
          sql: "UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?",
          params: [n.id, n.updated_at],
        });
        continue;
      }
      const remoteTitle = remote.title !== null && remote.title.length > 0 ? remote.title : null;
      const displaced = n.is_deleted !== 1 && (remote.content !== n.content || (remoteTitle !== null && remoteTitle !== n.title) || remote.isDeleted);
      if (displaced) {
        const ts = store.nowIso();
        ops.push({
          sql: "INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, dirty) SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?",
          params: [randomUuid(), `${n.title} (conflict copy ${ts.replace(/[:.]/g, "-")})`, ts, ts, n.id, n.updated_at],
        });
      }
      ops.push({
        sql: "UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?",
        params: [
          remoteTitle ?? n.title,
          remote.content,
          flag(remote.isPinned),
          flag(remote.isPublic),
          flag(remote.isDeleted),
          remote.updatedAt,
          remote.updatedAt,
          n.id,
          n.updated_at,
        ],
      });
      if (!displaced) {
        ops.push({
          sql: "UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?",
          params: [remote.updatedAt, n.id, n.updated_at],
        });
      }
    }
    for (const f of files) {
      ops.push({
        sql: "UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?",
        params: [flag(f.mime_type === "application/pdf"), f.id, f.updated_at],
      });
    }
    if (ops.length > 0) {
      const r = batch(store, ops);
      if (!r.ok) {
        return r;
      }
    }
    const applied = resp.applied;
    if (applied !== null && (applied.files < files.length || (resp.notes === null && applied.notes < notes.length))) {
      const r = store.setSyncState(REVISION_CURSOR, "0");
      if (!r.ok) {
        return err({ t: "store", error: r.error });
      }
    }
    observer.remoteChanged();
    return ok(true);
  }

  async pull(store: Store, observer: Observer, beforeBatch: (store: Store) => void = () => undefined): Promise<Result<boolean, SyncError>> {
    const b = this.bind(store);
    if (!b.ok) {
      return b;
    }
    const cursor = store.syncState(REVISION_CURSOR) ?? "0";
    observer.setStatus("pulling", null);
    const result = await this.doPull(store, observer, cursor, beforeBatch);
    if (!result.ok) {
      observer.setStatus("error", syncErrorKind(result.error));
    }
    return result;
  }

  private async doPull(store: Store, observer: Observer, cursor: string, beforeBatch: (store: Store) => void): Promise<Result<boolean, SyncError>> {
    const base = this.api.base();
    const fetched = await this.api.fetchJson("GET", `/api/sync/pull?cursor=${encodeUriComponent(cursor)}`, null, PullResponse);
    if (!fetched.ok) {
      return err({ t: "api", error: fetched.error });
    }
    const resp = fetched.data;
    const metaTotal = resp.notes.length + resp.files.length;
    observer.setProgress({ done: 0, total: metaTotal });
    const ops: Op[] = [];
    let changed = false;
    for (const n of resp.notes) {
      const dirty = localDirty(store, "notes", n.id);
      if (!dirty.ok) {
        return dirty;
      }
      if (dirty.data) {
        continue;
      }
      changed = true;
      const trimmed = n.title === null ? null : n.title.trim();
      const title = trimmed !== null && trimmed.length > 0 ? trimmed : null;
      ops.push({
        sql: `INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at, dirty)
                     VALUES (?, COALESCE(?, (SELECT title FROM notes WHERE id = ?), ${nextTitleSql("note")}), ?, ?, ?, ?, ?, ?, ?, 0)
                     ON CONFLICT(id) DO UPDATE SET
                       title = excluded.title, content = excluded.content, is_pinned = excluded.is_pinned,
                       is_public = excluded.is_public,
                       is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0
                     WHERE notes.dirty = 0`,
        params: [n.id, title, n.id, n.content, flag(n.isPinned), flag(n.isPublic), flag(n.isDeleted), n.createdAt, n.updatedAt, n.updatedAt],
      });
    }
    const toFetch: Fetch[] = [];
    const toDrop: { id: string; ext: string }[] = [];
    for (const f of resp.files) {
      const dirty = localDirty(store, "files", f.id);
      if (!dirty.ok) {
        return dirty;
      }
      if (dirty.data) {
        continue;
      }
      changed = true;
      let ext = extFromUrl(f.url);
      if (ext === "bin") {
        const local = rows(store, "SELECT ext FROM files WHERE id = ?1", z.object({ ext: z.string() }), [f.id]);
        if (!local.ok) {
          return local;
        }
        const first = local.data[0];
        if (first !== undefined) {
          ext = first.ext;
        }
      }
      const thumbnailUrl = f.thumbnailUrl !== null && f.thumbnailUrl.length > 0 ? f.thumbnailUrl : null;
      ops.push({
        sql: `INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 0, 0)
                 ON CONFLICT(id) DO UPDATE SET
                   name = excluded.name,
                   ext = CASE WHEN excluded.ext = 'bin' THEN files.ext ELSE excluded.ext END,
                   mime_type = excluded.mime_type,
                   size_bytes = excluded.size_bytes, has_thumbnail = excluded.has_thumbnail,
                   is_pinned = excluded.is_pinned, is_deleted = excluded.is_deleted,
                   updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0
                 WHERE files.dirty = 0 AND files.blob_dirty = 0`,
        params: [f.id, f.name, ext, f.mimeType, f.sizeBytes, flag(thumbnailUrl !== null), flag(f.isPinned), flag(f.isDeleted), f.createdAt, f.updatedAt],
      });
      if (f.isDeleted) {
        toDrop.push({ id: f.id, ext });
      } else {
        toFetch.push({ id: f.id, ext, url: stableFileUrl(base, f.id), thumbnailUrl: thumbnailUrl === null ? null : stableThumbnailUrl(base, f.id) });
      }
    }
    beforeBatch(store);
    if (ops.length > 0) {
      const r = batch(store, ops);
      if (!r.ok) {
        return r;
      }
    }
    observer.setProgress({ done: metaTotal, total: metaTotal });
    const uncached = rows(
      store,
      "SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0",
      z.object({ id: z.string(), ext: z.string(), has_thumbnail: z.number() }),
    );
    if (!uncached.ok) {
      return uncached;
    }
    for (const u of uncached.data) {
      if (!toFetch.some((f) => f.id === u.id)) {
        toFetch.push({
          url: stableFileUrl(base, u.id),
          id: u.id,
          ext: u.ext,
          thumbnailUrl: u.has_thumbnail !== 0 ? stableThumbnailUrl(base, u.id) : null,
        });
      }
    }
    let done = metaTotal;
    const total = metaTotal + toFetch.length;
    observer.setProgress({ done, total });
    for (const d of toDrop) {
      const dirty = localDirty(store, "files", d.id);
      if (!dirty.ok) {
        return dirty;
      }
      if (dirty.data) {
        continue;
      }
      this.blobs.remove(originalRel(d.id, d.ext));
      this.blobs.remove(thumbnailRel(d.id));
    }
    const cached = "UPDATE files SET storage_cached = 1 WHERE id = ?1 AND dirty = 0";
    const markCached = (id: string): Result<null, SyncError> => {
      try {
        store.db.prepare(cached).run(id);
        return ok(null);
      } catch (e) {
        return err(sqlFail(e));
      }
    };
    for (const f of toFetch) {
      observer.setProgress({ done, total });
      done += 1;
      const dirty = localDirty(store, "files", f.id);
      if (!dirty.ok) {
        return dirty;
      }
      if (dirty.data) {
        continue;
      }
      const original = originalRel(f.id, f.ext);
      if (this.blobs.has(original)) {
        const m = markCached(f.id);
        if (!m.ok) {
          return m;
        }
        continue;
      }
      const bytes = await this.api.download(f.url);
      if (!bytes.ok) {
        continue;
      }
      if (!this.blobs.write(original, bytes.data).ok) {
        continue;
      }
      changed = true;
      if (f.thumbnailUrl !== null) {
        const thumb = await this.api.download(f.thumbnailUrl);
        const written = thumb.ok && this.blobs.write(thumbnailRel(f.id), thumb.data).ok;
        if (!written) {
          continue;
        }
      }
      const m = markCached(f.id);
      if (!m.ok) {
        return m;
      }
    }
    const pending = countPending(store);
    if (!pending.ok) {
      return pending;
    }
    if (pending.data === 0 && resp.cursor !== null && resp.cursor.length > 0) {
      const r = store.setSyncState(REVISION_CURSOR, resp.cursor);
      if (!r.ok) {
        return err({ t: "store", error: r.error });
      }
    }
    observer.setProgress({ done: total, total });
    if (changed) {
      observer.remoteChanged();
    }
    return ok(changed);
  }
}
