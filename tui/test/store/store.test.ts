import { Database } from "bun:sqlite";
import { expect, test } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { z } from "zod";
import { backfillTitlesSql, nextTitleSql } from "../../src/engine/titles";
import { createDirOwnerOnly, createOwnerOnly, mode, tighten, writeOwnerOnly } from "../../src/store/fsx";
import { heldElsewhere, noteLockPath, tryLock } from "../../src/store/locks";
import { DataDir, legacyDir } from "../../src/store/paths";
import { BlobDir, extensionOf, fileOriginalRel, migrate, originalRel, REVISION_CURSOR, SCHEMA_VERSION, Store, SYNC_SERVER, thumbnailRel } from "../../src/store/repo";
import { Secret } from "../../src/store/settings";
import { State, STATE_KEYS } from "../../src/store/state";
import { storeErrorText } from "../../src/store/errors";
import { loadUndo, removeUndo, saveUndo, undoFile } from "../../src/store/undo";
import { must } from "../net/device";
import { cases, expected } from "../golden/load";

function temp(): string {
  return mkdtempSync(join(tmpdir(), "raven-store-"));
}

function memory(): Store {
  const s = must(Store.openInMemory());
  s.setClock(() => 1_794_535_978_898);
  return s;
}

function num(store: Store, sql: string, ...args: string[]): number {
  const row = z.record(z.string(), z.unknown()).parse(store.db.prepare(sql).get(...args));
  const v = Object.values(row)[0];
  return typeof v === "number" ? v : Number.NaN;
}

test("the trash: a restore is pushed and a hard delete removes the row", () => {
  const store = memory();
  const a = must(store.createNote({ content: "a" }));
  const b = must(store.createNote({ content: "b" }));
  must(store.deleteNote(a.id));
  must(store.deleteNote(b.id));
  must(store.restoreNote(a.id));
  expect(num(store, "SELECT dirty FROM notes WHERE id = ?1", a.id)).toBe(1);
  must(store.hardDeleteNote(b.id));
  expect(num(store, "SELECT COUNT(*) FROM notes")).toBe(1);
});

test("an edit keeps the title and a bookmark sticks", () => {
  const store = memory();
  const named = must(store.createNote({ title: "Project Atlas", content: "# Different body" }));
  expect(named.title).toBe("Project Atlas");
  const edited = must(store.updateNote(named.id, { content: "Changed body", isBookmarked: true }));
  expect(edited === null ? null : [edited.title, edited.content, edited.isBookmarked]).toEqual(["Project Atlas", "Changed body", true]);
  must(store.updateNote(named.id, { title: "Renamed" }));
  const renamed = store.getNote(named.id);
  expect(renamed === null ? null : [renamed.title, renamed.content]).toEqual(["Renamed", "Changed body"]);
  const b = must(store.createNote({ content: "x" }));
  must(store.deleteNote(b.id));
  expect(must(store.createNote({ title: " \t " })).title).toBe("new note (2)");
});

test("a rename is one transaction and only marks what it rewrote", () => {
  const store = memory();
  const target = must(store.createNote({ title: "Old" }));
  const linking = must(store.createNote({ content: "see [[Old]] and [[Old#Part|alias]]" }));
  const bystander = must(store.createNote({ content: "Old, but not a link" }));
  store.db.run("UPDATE notes SET dirty = 0");
  must(store.updateNote(target.id, { title: "New" }));
  const dirty = (id: string): number => num(store, "SELECT dirty FROM notes WHERE id = ?1", id);
  expect(store.getNote(linking.id)?.content).toBe("see [[New]] and [[New#Part|alias]]");
  expect([dirty(target.id), dirty(linking.id), dirty(bystander.id)]).toEqual([1, 1, 0]);
  const after = store.getNote(bystander.id);
  expect(after === null ? null : [after.content, after.updatedAt]).toEqual(["Old, but not a link", bystander.updatedAt]);
});

test("writes mark the row dirty and stamps always increase", () => {
  const store = memory();
  const note = must(store.createNote({}));
  expect(note.createdAt).toBe("2026-11-13T02:12:58.898Z");
  expect(note.updatedAt).toBe(note.createdAt);
  store.db.run("UPDATE notes SET dirty = 0");
  const saved = must(store.updateNote(note.id, { content: "hello" }));
  expect(saved?.updatedAt).toBe("2026-11-13T02:12:58.899Z");
  expect(saved?.createdAt).toBe(note.createdAt);
  expect(num(store, "SELECT dirty FROM notes")).toBe(1);
});

test("the list hides the trash and puts bookmarks first", () => {
  const store = memory();
  const first = must(store.createNote({ title: "first" }));
  const second = must(store.createNote({ title: "second" }));
  const third = must(store.createNote({ title: "third" }));
  must(store.updateNote(first.id, { isBookmarked: true }));
  must(store.deleteNote(second.id));
  expect(store.listNotes().map((n) => n.title)).toEqual(["first", "third"]);
  expect(store.getNote(second.id)).toBeNull();
  expect(must(store.updateNote(second.id, { content: "x" }))).toBeNull();
  expect(store.getNote(third.id)).not.toBeNull();
});

test("a file on disk is at the newest schema", () => {
  const dir = temp();
  const store = must(Store.open(join(dir, "raven.db")));
  expect(num(store, "PRAGMA user_version")).toBe(SCHEMA_VERSION);
  store.close();
  rmSync(dir, { recursive: true, force: true });
});

test("default titles follow the typescript cases", () => {
  const golden = expected("titles", z.object({ cases: z.array(z.object({ next: z.string(), after: z.array(z.unknown()) })) }));
  const all = cases("titles", z.array(z.object({ name: z.string(), kind: z.string(), rows: z.array(z.object({ id: z.string(), title: z.string().nullable(), created_at: z.string() })) })));
  expect(all.length).toBe(golden.cases.length);
  all.forEach((c, i) => {
    const kind = c.kind === "hnote" ? "hnote" : "note";
    const table = `${kind}s`;
    const db = new Database(":memory:");
    db.run(`CREATE TABLE ${table} (id TEXT PRIMARY KEY, title TEXT, created_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0)`);
    for (const r of c.rows) {
      db.prepare(`INSERT INTO ${table} (id, title, created_at) VALUES (?1, ?2, ?3)`).run(r.id, r.title, r.created_at);
    }
    const next = z.object({ title: z.string() }).parse(db.query(`SELECT ${nextTitleSql(kind)} AS title`).get()).title;
    const want = golden.cases[i];
    expect(next).toBe(want?.next ?? "");
    db.run(backfillTitlesSql(kind));
    expect(db.query(`SELECT id, title, dirty FROM ${table} ORDER BY id`).all()).toEqual(want?.after ?? []);
    db.close();
  });
});

test("a database from a newer build is refused untouched", () => {
  const db = new Database(":memory:");
  db.run("PRAGMA user_version = 9");
  const r = migrate(db);
  expect(r.ok).toBe(false);
  expect(!r.ok && r.error.t === "newerSchema" && r.error.found === 9 && r.error.known === SCHEMA_VERSION).toBe(true);
  expect(db.query("SELECT name FROM sqlite_master WHERE type = 'table'").all()).toEqual([]);
});

test("a sync value is absent, then set, then replaced", () => {
  const store = memory();
  expect(store.syncState(REVISION_CURSOR)).toBeNull();
  must(store.setSyncState(REVISION_CURSOR, "7"));
  must(store.setSyncState(REVISION_CURSOR, "9"));
  expect(store.syncState(REVISION_CURSOR)).toBe("9");
});

test("the cursor and the queued deletions belong to one server", () => {
  const A = "http://127.0.0.1:1";
  const B = "http://127.0.0.1:2";
  const store = memory();
  const dirty = (id: string): number => num(store, "SELECT dirty FROM notes WHERE id = ?1", id);
  const trashed = must(store.createNote({ content: "trashed before the first sync" }));
  must(store.deleteNote(trashed.id));
  expect(must(store.bindSyncServer(A))).toBe(false);
  expect([store.syncState(REVISION_CURSOR), dirty(trashed.id)]).toEqual([null, 1]);
  must(store.setSyncState(REVISION_CURSOR, "41"));
  expect(must(store.bindSyncServer(A))).toBe(false);
  expect(store.syncState(REVISION_CURSOR)).toBe("41");
  const edited = must(store.createNote({ content: "written here" }));
  expect(must(store.bindSyncServer(B))).toBe(true);
  expect(store.syncState(REVISION_CURSOR)).toBe("0");
  expect(store.syncState(SYNC_SERVER)).toBe(B);
  expect([dirty(trashed.id), dirty(edited.id)]).toEqual([0, 1]);
  expect(store.getNote(edited.id)?.content).toBe("written here");
  expect(must(store.bindSyncServer(B))).toBe(false);
});

test("the old domain and the tailnet url are one server: the cursor and the queued deletions stay", () => {
  const old = "https://twozero-api.wq0x2e82a.com";
  const store = memory();
  const trashed = must(store.createNote({ content: "trashed before the move" }));
  must(store.deleteNote(trashed.id));
  expect(must(store.bindSyncServer(old))).toBe(false);
  must(store.setSyncState(REVISION_CURSOR, "41"));
  expect(must(store.bindSyncServer("https://0x2e82a.tailc92ff8.ts.net:8443"))).toBe(false);
  expect(store.syncState(REVISION_CURSOR)).toBe("41");
  expect(store.syncState(SYNC_SERVER)).toBe(old);
  expect(num(store, "SELECT dirty FROM notes WHERE id = ?1", trashed.id)).toBe(1);
  expect(must(store.bindSyncServer(old))).toBe(false);
  expect(store.syncState(REVISION_CURSOR)).toBe("41");
  expect(num(store, "SELECT dirty FROM notes WHERE id = ?1", trashed.id)).toBe(1);
  expect(must(store.bindSyncServer("http://127.0.0.1:1"))).toBe(true);
  expect(store.syncState(REVISION_CURSOR)).toBe("0");
});

test("a cursor without a recorded server is not trusted", () => {
  const store = memory();
  must(store.setSyncState(REVISION_CURSOR, "41"));
  expect(must(store.bindSyncServer("http://127.0.0.1:1"))).toBe(true);
  expect(store.syncState(REVISION_CURSOR)).toBe("0");
});

test("a secret never prints itself", () => {
  const secret = new Secret("hunter2-hunter2");
  expect(String(secret)).toBe("Secret(…)");
  expect(Bun.inspect(secret)).not.toContain("hunter2");
  expect(JSON.stringify({ secret })).not.toContain("hunter2");
  expect(new Secret("  trimmed \n").expose()).toBe("trimmed");
  expect(secret.masked()).toBe("•••••••••••••••");
  expect(String(new Secret())).toBe("Secret(empty)");
});

test("a rel path cannot leave the blob dir", () => {
  const dir = temp();
  const blobs = new BlobDir(join(dir, "blobs"));
  expect(blobs.path("../../etc/passwd")).toBe(join(dir, "blobs", "etc/passwd"));
  expect(blobs.path("/abs/x.png")).toBe(join(dir, "blobs", "abs/x.png"));
  expect(blobs.path("files/a/./original.png")).toBe(join(dir, "blobs", "files/a/original.png"));
  rmSync(dir, { recursive: true, force: true });
});

test("bytes round trip and removing twice is fine", () => {
  const dir = temp();
  const blobs = new BlobDir(join(dir, "blobs"));
  const rel = originalRel("1", "png");
  expect(blobs.has(rel)).toBe(false);
  expect(blobs.read(rel)).toBeNull();
  must(blobs.write(rel, new TextEncoder().encode("png")));
  expect(blobs.has(rel)).toBe(true);
  expect(new TextDecoder().decode(blobs.read(rel) ?? new Uint8Array())).toBe("png");
  expect(existsSync(blobs.path(rel).replace(/\.png$/, ".part"))).toBe(false);
  must(blobs.remove(rel));
  must(blobs.remove(rel));
  expect(blobs.has(rel)).toBe(false);
  rmSync(dir, { recursive: true, force: true });
});

test("the key layout and extensions match the typescript", () => {
  expect(originalRel("abc", "pdf")).toBe("files/abc/original.pdf");
  expect(originalRel("abc", "")).toBe("files/abc/original.bin");
  expect(thumbnailRel("abc")).toBe("files/abc/thumbnail.png");
  const pairs: Array<[string, string]> = [
    ["photo.PNG", "png"],
    ["archive.tar.gz", "gz"],
    ["no-extension", "bin"],
    ["trailing.", "bin"],
    ["weird.p-g", "bin"],
    ["long.abcdefghi", "bin"],
    [".hidden", "hidden"],
  ];
  for (const [name, ext] of pairs) {
    expect(extensionOf(name)).toBe(ext);
  }
});

test("a file made here is cached and queued for upload", () => {
  const dir = temp();
  const blobs = new BlobDir(join(dir, "blobs"));
  const store = memory();
  const id = must(store.createFileFromBytes(blobs, "scan.PDF", "", new TextEncoder().encode("%PDF-1.7")));
  expect(new TextDecoder().decode(blobs.read(originalRel(id, "pdf")) ?? new Uint8Array())).toBe("%PDF-1.7");
  expect(store.db.prepare("SELECT ext, mime_type, size_bytes, storage_cached, dirty, blob_dirty FROM files WHERE id = ?1").get(id)).toEqual({
    ext: "pdf",
    mime_type: "application/octet-stream",
    size_bytes: 8,
    storage_cached: 1,
    dirty: 1,
    blob_dirty: 1,
  });
  must(store.deleteFile(id));
  expect(num(store, "SELECT is_deleted FROM files WHERE id = ?1", id)).toBe(1);
  rmSync(dir, { recursive: true, force: true });
});

test("files list newest first without the trash", () => {
  const dir = temp();
  const blobs = new BlobDir(join(dir, "blobs"));
  const store = memory();
  const enc = (s: string): Uint8Array => new TextEncoder().encode(s);
  const first = must(store.createFileFromBytes(blobs, "a.png", "image/png", enc("one")));
  const second = must(store.createFileFromBytes(blobs, "b.pdf", "application/pdf", enc("twotwo")));
  const third = must(store.createFileFromBytes(blobs, "c.mp4", "video/mp4", enc("3")));
  must(store.deleteFile(third));
  const files = store.listFiles();
  expect(files.map((f) => f.id)).toEqual([second, first]);
  const pdf = files[0];
  expect(pdf === undefined ? null : [pdf.name, pdf.ext, pdf.sizeBytes, pdf.cached, pdf.hasThumbnail]).toEqual(["b.pdf", "pdf", 6, true, false]);
  if (pdf !== undefined) {
    expect(new TextDecoder().decode(blobs.read(fileOriginalRel(pdf)) ?? new Uint8Array())).toBe("twotwo");
  }
  expect(store.getFile(third)).toBeNull();
  rmSync(dir, { recursive: true, force: true });
});

test("a file rename keeps the id and queues the row", () => {
  const dir = temp();
  const blobs = new BlobDir(join(dir, "blobs"));
  const store = memory();
  const id = must(store.createFileFromBytes(blobs, "report.pdf", "application/pdf", new TextEncoder().encode("%PDF")));
  store.db.run("UPDATE files SET dirty = 0");
  const renamed = must(store.renameFile(id, "Renamed report"));
  expect(renamed === null ? null : [renamed.id, renamed.name, renamed.ext]).toEqual([id, "Renamed report", "pdf"]);
  expect(num(store, "SELECT dirty FROM files WHERE id = ?1", id)).toBe(1);
  must(store.deleteFile(id));
  expect(must(store.renameFile(id, "again"))).toBeNull();
  rmSync(dir, { recursive: true, force: true });
});

test("files are owner only and writes replace whole", () => {
  const dir = temp();
  const nested = join(dir, "a/b");
  must(createDirOwnerOnly(nested));
  expect(mode(nested)).toBe(0o700);
  const file = join(nested, "f");
  expect(must(createOwnerOnly(file, "one"))).toBe(true);
  expect(must(createOwnerOnly(file, "two"))).toBe(false);
  expect(readFileSync(file, "utf8")).toBe("one");
  must(writeOwnerOnly(file, "three"));
  expect(readFileSync(file, "utf8")).toBe("three");
  expect(mode(file)).toBe(0o600);
  expect(readdirSync(nested).length).toBe(1);
  rmSync(dir, { recursive: true, force: true });
});

test("a widened file is narrowed once", () => {
  const dir = temp();
  const file = join(dir, "f");
  writeFileSync(file, "x");
  chmodSync(file, 0o644);
  expect(must(tighten(file, false))).toBe(true);
  expect(mode(file)).toBe(0o600);
  expect(must(tighten(file, false))).toBe(false);
  rmSync(dir, { recursive: true, force: true });
});

function env(dir: string, isDev = false): { userDataDir: string | null; isDev: boolean; legacyDir: string | null } {
  return { userDataDir: dir, isDev, legacyDir: null };
}

test("the override wins and dev is a subdirectory", () => {
  const normal = must(DataDir.resolve(env("/tmp/x")));
  expect(normal.dbPath()).toBe("/tmp/x/raven.db");
  expect(normal.blobsDir()).toBe("/tmp/x/blobs");
  expect(normal.settingsPath()).toBe("/tmp/x/settings.toml");
  expect(normal.statePath()).toBe("/tmp/x/state.json");
  expect(normal.undoDir()).toBe("/tmp/x/undo");
  expect(normal.locksDir()).toBe("/tmp/x/locks");
  const dev = must(DataDir.resolve(env("/tmp/x", true)));
  expect(dev.base).toBe("/tmp/x");
  expect(dev.dbPath()).toBe("/tmp/x/dev/raven.db");
  expect(dev.settingsPath()).toBe("/tmp/x/dev/settings.toml");
});

test("a dev run and a normal run share no file", () => {
  const files = (d: DataDir): string[] => [d.dbPath(), d.blobsDir(), d.settingsPath(), d.statePath(), d.undoDir(), d.locksDir()];
  const normal = files(must(DataDir.resolve(env("/tmp/x"))));
  for (const f of files(must(DataDir.resolve(env("/tmp/x", true))))) {
    expect(f.startsWith("/tmp/x/dev/")).toBe(true);
    expect(normal).not.toContain(f);
  }
});

test("the default dir is .raven in home, never the desktop's", () => {
  const root = must(DataDir.resolve({ userDataDir: null, isDev: false, legacyDir: null })).root();
  expect(root.endsWith("/.raven")).toBe(true);
  expect(root).not.toContain("com.twozero");
});

test("the legacy dir is looked for only without an override", () => {
  expect(legacyDir({ userDataDir: "/tmp/x", isDev: false, legacyDir: null })).toBeNull();
  expect(legacyDir({ userDataDir: "/tmp/x", isDev: false, legacyDir: "/tmp/old" })).toBe("/tmp/old");
  const d = legacyDir({ userDataDir: null, isDev: false, legacyDir: null }) ?? "";
  expect(d.endsWith(process.platform === "darwin" ? "com.twozero.tui" : "raven-tui")).toBe(true);
});

test("the dirs are created owner only", () => {
  const dir = temp();
  const base = join(dir, ".raven");
  must(new DataDir(base, true).create());
  for (const p of [base, join(base, "dev"), join(base, "dev/blobs")]) {
    expect(mode(p)).toBe(0o700);
  }
  expect(existsSync(join(base, "blobs"))).toBe(false);
  rmSync(dir, { recursive: true, force: true });
});

test("a missing state file is empty and values round trip", () => {
  const dir = temp();
  const path = join(dir, "state.json");
  const state = must(State.load(path));
  expect(state.get(STATE_KEYS.NOTES_SORT)).toBeUndefined();
  expect(state.set(STATE_KEYS.NOTES_SORT, "title")).toBe(true);
  expect(state.set(STATE_KEYS.NOTES_SORT, "title")).toBe(false);
  expect(state.set("twozero.notes.workspace", { tabs: ["a"], active: "a" })).toBe(true);
  must(state.save());
  const reloaded = must(State.load(path));
  expect(reloaded.getStr(STATE_KEYS.NOTES_SORT)).toBe("title");
  expect(reloaded.get("twozero.notes.workspace")).toEqual({ tabs: ["a"], active: "a" });
  expect(reloaded.values).toEqual(state.values);
  expect(existsSync(join(dir, "state.json.tmp"))).toBe(false);
  expect(mode(path)).toBe(0o600);
  expect(readFileSync(path, "utf8")).toBe(`{\n  "twozero.notes.sort": "title",\n  "twozero.notes.workspace": {\n    "tabs": [\n      "a"\n    ],\n    "active": "a"\n  }\n}\n`);
  rmSync(dir, { recursive: true, force: true });
});

test("a broken state file is reported, not overwritten", () => {
  const dir = temp();
  const path = join(dir, "state.json");
  writeFileSync(path, "{ not json");
  const r = State.load(path);
  expect(!r.ok && storeErrorText(r.error).includes("state.json is not valid JSON")).toBe(true);
  expect(readFileSync(path, "utf8")).toBe("{ not json");
  rmSync(dir, { recursive: true, force: true });
});

test("undo files round trip and stay in their dir", () => {
  const dir = join(temp(), "undo");
  must(saveUndo(dir, "abc-123", new TextEncoder().encode("{}")));
  expect(new TextDecoder().decode(loadUndo(dir, "abc-123") ?? new Uint8Array())).toBe("{}");
  expect(undoFile(dir, "../../etc/passwd")).toBe(join(dir, "etcpasswd"));
  expect(mode(join(dir, "abc-123"))).toBe(0o600);
  removeUndo(dir, "abc-123");
  expect(loadUndo(dir, "abc-123")).toBeNull();
  must(saveUndo(dir, "x", new TextEncoder().encode("1")));
  must(saveUndo(dir, "x", new Uint8Array()));
  expect(loadUndo(dir, "x")).toBeNull();
  rmSync(dir, { recursive: true, force: true });
});

test("a lock is one holder's and goes with it", () => {
  const dir = temp();
  const path = noteLockPath(join(dir, "locks"), "n-1");
  const held = must(tryLock(path));
  expect(held).not.toBeNull();
  expect(must(tryLock(path))).toBeNull();
  expect(heldElsewhere(path)).toBe(true);
  expect(readFileSync(path, "utf8").trim()).toBe(String(process.pid));
  held?.release();
  expect(heldElsewhere(path)).toBe(false);
  const again = must(tryLock(path));
  expect(again).not.toBeNull();
  again?.release();
  expect(basename(noteLockPath("/l", "a/b"))).toBe("note-a_b");
  rmSync(dir, { recursive: true, force: true });
});
