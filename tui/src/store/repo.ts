import { Database, type SQLQueryBindings } from "bun:sqlite";
import { mkdirSync, renameSync, rmSync, statSync, writeFileSync, readFileSync } from "node:fs";
import { dirname, join, normalize as normalizePath, sep } from "node:path";
import { z } from "zod";
import { MIGRATIONS } from "../engine/schema";
import { nextTitleSql } from "../engine/titles";
import { NoteIndex, renameReferences, type Note } from "../core/knowledge";
import { err, errorText, ok, type Result } from "../result";
import { sameServer } from "../net/server";
import { ioError, type StoreError } from "./errors";

export const SCHEMA_VERSION = MIGRATIONS.length;

export type NoteWrite = { title?: string | null; content?: string | null; isBookmarked?: boolean | null; isPublic?: boolean | null };

export type FileAsset = {
  id: string;
  name: string;
  ext: string;
  mimeType: string;
  sizeBytes: number;
  hasThumbnail: boolean;
  isBookmarked: boolean;
  cached: boolean;
  createdAt: string;
  updatedAt: string;
};

export const REVISION_CURSOR = "revision_cursor";
export const SYNC_SERVER = "sync_server";

const NOTE_COLUMNS = "id, title, content, is_pinned, is_public, created_at, updated_at";
const FILE_COLUMNS = "id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, storage_cached, created_at, updated_at";

const NoteRow = z.object({
  id: z.string(),
  title: z.string(),
  content: z.string(),
  is_pinned: z.number(),
  is_public: z.number(),
  created_at: z.string(),
  updated_at: z.string(),
});

const FileRow = z.object({
  id: z.string(),
  name: z.string(),
  ext: z.string(),
  mime_type: z.string(),
  size_bytes: z.number(),
  has_thumbnail: z.number(),
  is_pinned: z.number(),
  storage_cached: z.number(),
  created_at: z.string(),
  updated_at: z.string(),
});

function toNote(row: z.infer<typeof NoteRow>): Note {
  return {
    id: row.id,
    title: row.title,
    content: row.content,
    isBookmarked: row.is_pinned === 1,
    isPublic: row.is_public === 1,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function toFile(row: z.infer<typeof FileRow>): FileAsset {
  return {
    id: row.id,
    name: row.name,
    ext: row.ext,
    mimeType: row.mime_type,
    sizeBytes: Math.max(0, row.size_bytes),
    hasThumbnail: row.has_thumbnail !== 0,
    isBookmarked: row.is_pinned !== 0,
    cached: row.storage_cached !== 0,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
}

function trimmedTitle(title: string | null | undefined): string | null {
  if (title === null || title === undefined) {
    return null;
  }
  const t = title.trim();
  return t === "" ? null : t;
}

export function isoFromMillis(ms: number): string {
  return new Date(ms).toISOString();
}

function sqlite(e: unknown): StoreError {
  return { t: "sqlite", message: errorText(e) };
}

const Version = z.object({ user_version: z.number() });

export function userVersion(db: Database): number {
  const row = Version.safeParse(db.query("PRAGMA user_version").get());
  return row.success ? row.data.user_version : 0;
}

export function migrate(db: Database): Result<null, StoreError> {
  const version = userVersion(db);
  if (version > SCHEMA_VERSION) {
    return err({ t: "newerSchema", found: version, known: SCHEMA_VERSION });
  }
  try {
    MIGRATIONS.forEach((migration, i) => {
      if (i < version) {
        return;
      }
      db.transaction(() => {
        db.run(migration);
        db.run(`PRAGMA user_version = ${String(i + 1)}`);
      })();
    });
  } catch (e) {
    return err(sqlite(e));
  }
  return ok(null);
}

export type Clock = () => number;

export class Store {
  readonly db: Database;
  readonly path: string | null;
  clock: Clock = () => Date.now();
  private lastWriteMs = 0;

  private constructor(db: Database, path: string | null) {
    this.db = db;
    this.path = path;
  }

  static open(path: string): Result<Store, StoreError> {
    let db: Database;
    try {
      db = new Database(path, { create: true });
      db.run("PRAGMA journal_mode = WAL");
      db.run("PRAGMA foreign_keys = ON");
      db.run("PRAGMA busy_timeout = 5000");
    } catch (e) {
      return err(sqlite(e));
    }
    return Store.with(db, path);
  }

  static openInMemory(): Result<Store, StoreError> {
    return Store.with(new Database(":memory:"), null);
  }

  private static with(db: Database, path: string | null): Result<Store, StoreError> {
    const m = migrate(db);
    if (!m.ok) {
      db.close();
      return m;
    }
    return ok(new Store(db, path));
  }

  close(): void {
    this.db.close();
  }

  undoDir(): string | null {
    return this.path === null ? null : join(dirname(this.path), "undo");
  }

  setClock(clock: Clock): void {
    this.clock = clock;
  }

  nowIso(): string {
    this.lastWriteMs = Math.max(this.clock(), this.lastWriteMs + 1);
    return isoFromMillis(this.lastWriteMs);
  }

  private notes(sql: string, ...params: SQLQueryBindings[]): Note[] {
    return this.db
      .query(sql)
      .all(...params)
      .map((r) => toNote(NoteRow.parse(r)));
  }

  listNotes(): Note[] {
    return this.notes(`SELECT ${NOTE_COLUMNS} FROM notes WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC`);
  }

  getNote(id: string): Note | null {
    return this.notes(`SELECT ${NOTE_COLUMNS} FROM notes WHERE id = ?1 AND is_deleted = 0`, id)[0] ?? null;
  }

  createNote(body: NoteWrite): Result<Note, StoreError> {
    const id = crypto.randomUUID();
    const ts = this.nowIso();
    try {
      this.db
        .query(
          `INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?1, COALESCE(?2, ${nextTitleSql("note")}), ?3, ?4, 0, ?5, ?5, 1)`,
        )
        .run(id, trimmedTitle(body.title), body.content ?? "", body.isBookmarked === true ? 1 : 0, ts);
    } catch (e) {
      return err(sqlite(e));
    }
    const note = this.getNote(id);
    return note === null ? err({ t: "sqlite", message: "the row was just inserted" }) : ok(note);
  }

  updateNote(id: string, body: NoteWrite): Result<Note | null, StoreError> {
    let title: string | null = null;
    let content = body.content ?? null;
    const referenceWrites: Array<[string, string, string, string]> = [];
    try {
      if (body.title !== undefined && body.title !== null) {
        const all = this.listNotes();
        const given = trimmedTitle(body.title);
        let newTitle: string;
        if (given !== null) {
          newTitle = given;
        } else {
          const row = z.object({ title: z.string() }).parse(this.db.query(`SELECT ${nextTitleSql("note")} AS title`).get());
          newTitle = row.title;
        }
        if (all.some((n) => n.id === id && n.title !== newTitle)) {
          const notes = all.map((n) => (content !== null && n.id === id ? { ...n, content } : n));
          const index = new NoteIndex(notes);
          for (const change of renameReferences(index, id, newTitle)) {
            if (change.id === id) {
              content = change.content;
            } else {
              const before = all.find((n) => n.id === change.id);
              if (before !== undefined) {
                referenceWrites.push([change.content, this.nowIso(), change.id, before.content]);
              }
            }
          }
        }
        title = newTitle;
      }
      const sets: string[] = [];
      const args: SQLQueryBindings[] = [];
      if (title !== null) {
        sets.push(`title = COALESCE(?, ${nextTitleSql("note")})`);
        args.push(title);
      }
      if (content !== null) {
        sets.push("content = ?");
        args.push(content);
      }
      if (body.isBookmarked !== undefined && body.isBookmarked !== null) {
        sets.push("is_pinned = ?");
        args.push(body.isBookmarked ? 1 : 0);
      }
      if (body.isPublic !== undefined && body.isPublic !== null) {
        sets.push("is_public = ?");
        args.push(body.isPublic ? 1 : 0);
      }
      if (sets.length === 0) {
        return ok(this.getNote(id));
      }
      args.push(this.nowIso());
      args.push(id);
      this.db.transaction(() => {
        this.db.query(`UPDATE notes SET ${sets.join(", ")}, updated_at = ?, dirty = 1 WHERE id = ?`).run(...args);
        for (const [c, ts, note, before] of referenceWrites) {
          this.db.query("UPDATE notes SET content = ?, updated_at = ?, dirty = 1 WHERE id = ? AND content = ? AND is_deleted = 0").run(c, ts, note, before);
        }
      })();
    } catch (e) {
      return err(sqlite(e));
    }
    return ok(this.getNote(id));
  }

  private exec(sql: string, ...params: SQLQueryBindings[]): Result<null, StoreError> {
    try {
      this.db.query(sql).run(...params);
      return ok(null);
    } catch (e) {
      return err(sqlite(e));
    }
  }

  deleteNote(id: string): Result<null, StoreError> {
    return this.exec("UPDATE notes SET is_deleted = 1, updated_at = ?1, dirty = 1 WHERE id = ?2", this.nowIso(), id);
  }

  listTrashedNotes(): Note[] {
    return this.notes(`SELECT ${NOTE_COLUMNS} FROM notes WHERE is_deleted = 1 ORDER BY updated_at DESC`);
  }

  restoreNote(id: string): Result<null, StoreError> {
    return this.exec("UPDATE notes SET is_deleted = 0, updated_at = ?1, dirty = 1 WHERE id = ?2", this.nowIso(), id);
  }

  hardDeleteNote(id: string): Result<null, StoreError> {
    return this.exec("DELETE FROM notes WHERE id = ?1", id);
  }

  listFiles(): FileAsset[] {
    return this.db
      .query(`SELECT ${FILE_COLUMNS} FROM files WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC`)
      .all()
      .map((r) => toFile(FileRow.parse(r)));
  }

  getFile(id: string): FileAsset | null {
    const r = this.db.query(`SELECT ${FILE_COLUMNS} FROM files WHERE id = ?1 AND is_deleted = 0`).get(id);
    return r === null ? null : toFile(FileRow.parse(r));
  }

  renameFile(id: string, name: string): Result<FileAsset | null, StoreError> {
    const r = this.exec("UPDATE files SET name = ?1, updated_at = ?2, dirty = 1 WHERE id = ?3 AND is_deleted = 0", name, this.nowIso(), id);
    return r.ok ? ok(this.getFile(id)) : r;
  }

  createFileFromBytes(blobs: BlobDir, name: string, mimeType: string, bytes: Uint8Array): Result<string, StoreError> {
    const id = crypto.randomUUID();
    const ext = extensionOf(name);
    const ts = this.nowIso();
    const w = blobs.write(originalRel(id, ext), bytes);
    if (!w.ok) {
      return w;
    }
    const mime = mimeType === "" ? "application/octet-stream" : mimeType;
    const r = this.exec(
      "INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty) VALUES (?1, ?2, ?3, ?4, ?5, 0, 0, 0, 1, ?6, ?6, 1, 1)",
      id,
      name,
      ext,
      mime,
      bytes.length,
      ts,
    );
    return r.ok ? ok(id) : r;
  }

  deleteFile(id: string): Result<null, StoreError> {
    return this.exec("UPDATE files SET is_deleted = 1, updated_at = ?1, dirty = 1 WHERE id = ?2", this.nowIso(), id);
  }

  syncState(key: string): string | null {
    const r = z.object({ value: z.string() }).safeParse(this.db.query("SELECT value FROM sync_state WHERE key = ?1").get(key));
    return r.success ? r.data.value : null;
  }

  setSyncState(key: string, value: string): Result<null, StoreError> {
    return this.exec("INSERT INTO sync_state (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value);
  }

  bindSyncServer(server: string): Result<boolean, StoreError> {
    const bound = this.syncState(SYNC_SERVER);
    if (bound === server) {
      return ok(false);
    }
    if (bound !== null && sameServer(bound, server)) {
      const r = this.setSyncState(SYNC_SERVER, server);
      return r.ok ? ok(false) : r;
    }
    const cursor = this.syncState(REVISION_CURSOR);
    const moved = bound !== null || (cursor !== null && cursor !== "0");
    const SET = "INSERT INTO sync_state (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value";
    try {
      this.db.transaction(() => {
        if (moved) {
          this.db.query(SET).run(REVISION_CURSOR, "0");
          this.db.run("UPDATE notes SET dirty = 0 WHERE dirty = 1 AND is_deleted = 1");
          this.db.run("UPDATE files SET dirty = 0, blob_dirty = 0 WHERE (dirty = 1 OR blob_dirty = 1) AND is_deleted = 1");
        }
        this.db.query(SET).run(SYNC_SERVER, server);
      })();
    } catch (e) {
      return err(sqlite(e));
    }
    return ok(moved);
  }
}

export function originalRel(id: string, ext: string): string {
  return `files/${id}/original.${ext === "" ? "bin" : ext}`;
}

export function thumbnailRel(id: string): string {
  return `files/${id}/thumbnail.png`;
}

export function fileOriginalRel(f: FileAsset): string {
  return originalRel(f.id, f.ext);
}

export function extensionOf(name: string): string {
  const dot = name.lastIndexOf(".");
  if (dot < 0 || dot + 1 >= name.length) {
    return "bin";
  }
  const ext = name.slice(dot + 1).toLowerCase();
  return ext.length >= 1 && ext.length <= 8 && /^[a-z0-9]+$/.test(ext) ? ext : "bin";
}

export class BlobDir {
  readonly root: string;

  constructor(root: string) {
    this.root = root;
  }

  path(rel: string): string {
    const parts = normalizePath(rel)
      .split(sep)
      .filter((p) => p !== "" && p !== "." && p !== "..");
    return join(this.root, ...parts);
  }

  has(rel: string): boolean {
    try {
      return statSync(this.path(rel)).isFile();
    } catch {
      return false;
    }
  }

  read(rel: string): Uint8Array | null {
    try {
      return new Uint8Array(readFileSync(this.path(rel)));
    } catch {
      return null;
    }
  }

  write(rel: string, bytes: Uint8Array): Result<null, StoreError> {
    const path = this.path(rel);
    const parent = dirname(path);
    try {
      mkdirSync(parent, { recursive: true });
    } catch (e) {
      return err(ioError(parent, e));
    }
    const temp = path.replace(/\.[^./]*$/, "") + `.part-${String(process.pid)}`;
    try {
      writeFileSync(temp, bytes);
    } catch (e) {
      return err(ioError(temp, e));
    }
    try {
      renameSync(temp, path);
    } catch (e) {
      return err(ioError(path, e));
    }
    return ok(null);
  }

  remove(rel: string): Result<null, StoreError> {
    const path = this.path(rel);
    try {
      rmSync(path, { force: true });
      return ok(null);
    } catch (e) {
      return err(ioError(path, e));
    }
  }
}
