import { join } from "node:path";
import { z } from "zod";
import type { SQLQueryBindings } from "bun:sqlite";
import type { Note } from "../../src/core/knowledge";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { StatusStore } from "../../src/net/status";
import { countPending, Engine, type SyncError } from "../../src/net/sync";
import type { Result } from "../../src/result";
import { BlobDir, originalRel, REVISION_CURSOR, Store } from "../../src/store/repo";
import { Secret } from "../../src/store/settings";
import type { FakeApi } from "../kit/fakeApi";
import { TempData } from "../kit/tempData";

export function must<T, E>(r: Result<T, E>): T {
  if (!r.ok) {
    throw new Error(`expected ok: ${JSON.stringify(r.error)}`);
  }
  return r.data;
}

export class Device {
  readonly data: TempData;
  readonly store: Store;
  readonly engine: Engine;
  readonly status = new StatusStore();

  constructor(api: FakeApi, token = "") {
    this.data = new TempData();
    this.store = must(Store.open(this.data.dbPath()));
    const http = new HttpClient("loopbackOnly");
    this.engine = new Engine(new ApiClient(http, api.url(), new Secret(token)), new BlobDir(join(this.data.path, "blobs")));
  }

  dbPath(): string {
    return this.data.dbPath();
  }

  blobs(): BlobDir {
    return new BlobDir(join(this.data.path, "blobs"));
  }

  push(): Promise<Result<boolean, SyncError>> {
    return this.engine.push(this.store, this.status);
  }

  pull(): Promise<Result<boolean, SyncError>> {
    return this.engine.pull(this.store, this.status);
  }

  syncNow(): Promise<Result<null, SyncError>> {
    return this.engine.syncNow(this.store, this.status);
  }

  pending(): number {
    return must(countPending(this.store));
  }

  create(title: string, content: string): Note {
    return must(this.store.createNote({ title, content }));
  }

  edit(id: string, content: string): void {
    const n = must(this.store.updateNote(id, { content }));
    if (n === null) {
      throw new Error("the note exists");
    }
  }

  content(id: string): string | null {
    const n = this.store.getNote(id);
    return n === null ? null : n.content;
  }

  cursor(): string | null {
    return this.store.syncState(REVISION_CURSOR);
  }

  titles(): string[] {
    return this.store
      .listNotes()
      .map((n) => n.title)
      .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  }

  text(sql: string, arg: string): string | null {
    const row = z.record(z.string(), z.unknown()).nullable().parse(this.store.db.prepare(sql).get(arg));
    if (row === null) {
      return null;
    }
    const v = Object.values(row)[0];
    return typeof v === "string" ? v : null;
  }

  number(sql: string, arg: string): number {
    const row = z.record(z.string(), z.unknown()).parse(this.store.db.prepare(sql).get(arg));
    const v = Object.values(row)[0];
    return typeof v === "number" ? v : Number.NaN;
  }

  exec(sql: string, ...params: SQLQueryBindings[]): void {
    this.store.db.prepare(sql).run(...params);
  }

  addFile(id: string, name: string, ext: string, mime: string, bytes: Uint8Array): void {
    must(this.blobs().write(originalRel(id, ext), bytes));
    this.exec(
      "INSERT INTO files(id,name,ext,mime_type,size_bytes,created_at,updated_at,dirty,blob_dirty,storage_cached) VALUES (?1,?2,?3,?4,?5,'2026-09-15T04:00:00.000Z','2026-09-15T04:00:00.000Z',1,1,1)",
      id,
      name,
      ext,
      mime,
      bytes.length,
    );
  }

  close(): void {
    this.store.close();
    this.data.remove();
  }
}

export async function editElsewhere(db: string, id: string, content: string): Promise<void> {
  await Bun.sleep(3);
  const other = must(Store.open(db));
  const n = must(other.updateNote(id, { content }));
  other.close();
  if (n === null) {
    throw new Error("the note exists");
  }
}
