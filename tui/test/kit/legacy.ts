import { Database } from "bun:sqlite";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { z } from "zod";
import { BlobDir, migrate as migrateSchema, Store } from "../../src/store/repo";

export const TOKEN = "tok-legacy-0123456789";
export const DEV_TOKEN = "tok-legacy-dev-0123456789";
export const ANTHROPIC_KEY = "sk-ant-legacy-0123456789";
export const SERVER = "http://127.0.0.1:47001";
export const DEV_SERVER = "http://127.0.0.1:47002";
export const CURSOR = "4242";

export type Legacy = { dir: string; notes: number; notesInWal: number; devNotes: number; blobs: Map<string, Uint8Array> };

function ensure<T>(r: { ok: true; data: T } | { ok: false; error: unknown }): T {
  if (!r.ok) {
    throw new Error(JSON.stringify(r.error));
  }
  return r.data;
}

function database(build: string, target: string, blobs: string, label: string, notes: number, inWal: number): Array<[string, Uint8Array]> {
  const path = join(build, `${label}.db`);
  const store = ensure(Store.open(path));
  store.setClock(() => 1_763_000_000_000);
  const blobDir = new BlobDir(blobs);
  for (let n = 0; n < notes; n++) {
    const text = `${label} note ${String(n)}\n\nbody of ${label} ${String(n)} with [[${label} note ${String((n + 1) % Math.max(1, notes))}]]`;
    ensure(store.createNote({ content: text }));
  }
  const bytes = new TextEncoder().encode(`%PDF-1.7 ${label} attachment`);
  const id = ensure(store.createFileFromBytes(blobDir, "scan.pdf", "application/pdf", bytes));
  ensure(store.setSyncState("revision_cursor", CURSOR));
  ensure(store.setSyncState("sync_server", label === "dev" ? DEV_SERVER : SERVER));
  store.db.run("PRAGMA wal_checkpoint(TRUNCATE)");
  store.db.run("PRAGMA wal_autocheckpoint = 0");
  for (let n = 0; n < inWal; n++) {
    ensure(store.createNote({ content: `${label} unflushed ${String(n)}\n\nonly in the wal` }));
  }
  for (const suffix of ["", "-wal", "-shm"]) {
    if (existsSync(`${path}${suffix}`)) {
      copyFileSync(`${path}${suffix}`, `${target}${suffix}`);
    }
  }
  store.close();
  return [[`files/${id}/original.pdf`, bytes]];
}

export function build(dir: string): Legacy {
  mkdirSync(dir, { recursive: true });
  const work = mkdtempSync(join(tmpdir(), "raven-legacy-build-"));
  const blobs = new Map<string, Uint8Array>();
  for (const [rel, bytes] of database(work, join(dir, "twozero.db"), join(dir, "blobs"), "main", 12, 3)) {
    blobs.set(`blobs/${rel}`, bytes);
  }
  for (const [rel, bytes] of database(work, join(dir, "twozero-dev.db"), join(dir, "blobs-dev"), "dev", 2, 1)) {
    blobs.set(`blobs-dev/${rel}`, bytes);
  }
  rmSync(work, { recursive: true, force: true });
  const settings = {
    "twozero.server": SERVER,
    "twozero.notes.sort": "title",
    "twozero.notes.workspace": { tabs: [{ kind: "note", id: "x" }], active: 0 },
    "twozero.notes.filesWidth": 300,
    "twozero.notes.modes": { x: "source" },
    "twozero.notes.positions": { x: { anchor: 3, head: 3, scrollTop: 0 } },
    "twozero.graph.settings": { tags: false, attachments: true, orphans: false, labels: 1, version: 2 },
    "twozero.tui.graphics": { ghostty: { graphics: "kitty" } },
    "twozero.tui.images": "halfblocks",
  };
  writeFileSync(join(dir, "settings.json"), `${JSON.stringify(settings, null, 2)}\n`);
  writeFileSync(join(dir, "settings-dev.json"), `${JSON.stringify({ "twozero.server": DEV_SERVER }, null, 2)}\n`);
  writeFileSync(join(dir, "api-token"), `${TOKEN}\n`);
  writeFileSync(join(dir, "api-token-dev"), `${DEV_TOKEN}\n`);
  writeFileSync(join(dir, "anthropic-api-key"), `${ANTHROPIC_KEY}\n`);
  writeFileSync(join(dir, "lock"), "");
  return { dir, notes: 15, notesInWal: 3, devNotes: 3, blobs };
}

export function snapshot(dir: string): Map<string, string> {
  const out = new Map<string, string>();
  const walk = (d: string): void => {
    for (const name of readdirSync(d).sort()) {
      const path = join(d, name);
      if (statSync(path).isDirectory()) {
        walk(path);
      } else {
        out.set(relative(dir, path), Buffer.from(readFileSync(path)).toString("base64"));
      }
    }
  };
  walk(dir);
  return new Map([...out.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)));
}

function cell(v: unknown): string {
  if (v === null) {
    return "NULL";
  }
  if (typeof v === "number" || typeof v === "bigint") {
    return String(v);
  }
  if (typeof v === "string") {
    return v;
  }
  if (v instanceof Uint8Array) {
    return `blob:${String(Array.from(v))}`;
  }
  return String(v);
}

function scratchCopy(db: string, withWal: boolean): { path: string; dir: string } {
  const dir = mkdtempSync(join(tmpdir(), "raven-legacy-read-"));
  const path = join(dir, "copy.db");
  copyFileSync(db, path);
  if (withWal && existsSync(`${db}-wal`)) {
    copyFileSync(`${db}-wal`, `${path}-wal`);
  }
  return { path, dir };
}

export function notesWithoutWal(db: string): number {
  const c = scratchCopy(db, false);
  const store = ensure(Store.open(c.path));
  const n = z.object({ n: z.number() }).parse(store.db.query("SELECT COUNT(*) AS n FROM notes").get()).n;
  store.close();
  rmSync(c.dir, { recursive: true, force: true });
  return n;
}

export function rows(db: string, table: string): string[][] {
  const c = scratchCopy(db, true);
  const store = ensure(Store.open(c.path));
  const order = table === "sync_state" ? "key" : "id";
  const out = store.db
    .query(`SELECT * FROM ${table} ORDER BY ${order}`)
    .values()
    .map((r) => r.map(cell));
  store.close();
  rmSync(c.dir, { recursive: true, force: true });
  return out;
}

export function buildWalOnly(dir: string, notes: number): Legacy {
  mkdirSync(dir, { recursive: true });
  const work = mkdtempSync(join(tmpdir(), "raven-legacy-wal-"));
  const path = join(work, "v1.db");
  const db = new Database(path, { create: true });
  db.run("PRAGMA journal_mode = WAL");
  db.run("PRAGMA wal_autocheckpoint = 0");
  ensure(migrateSchema(db));
  const body = "lorem ipsum dolor sit amet ".repeat(110);
  const insert = db.prepare("INSERT INTO notes (id, content, title, created_at, updated_at, dirty) VALUES (?1, ?2, ?3, ?4, ?4, 1)");
  for (let n = 0; n < notes; n++) {
    insert.run(`n${String(n).padStart(4, "0")}`, `note ${String(n)}\n\n${body}`, `note ${String(n)}`, "2026-11-01T00:00:00.000Z");
  }
  db.prepare("INSERT INTO sync_state (key, value) VALUES ('revision_cursor', ?1)").run(CURSOR);
  for (const suffix of ["", "-wal"]) {
    copyFileSync(`${path}${suffix}`, join(dir, `twozero.db${suffix}`));
  }
  db.close();
  rmSync(work, { recursive: true, force: true });
  writeFileSync(join(dir, "lock"), "");
  return { dir, notes, notesInWal: notes, devNotes: 0, blobs: new Map() };
}
