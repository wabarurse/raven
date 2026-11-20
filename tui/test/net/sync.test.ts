import { afterEach, expect, test } from "bun:test";
import { join } from "node:path";
import { readFileSync } from "node:fs";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { PROD_API_URL } from "../../src/net/server";
import { StatusStore } from "../../src/net/status";
import { countPending, Engine, extFromUrl, syncErrorKind, syncErrorText } from "../../src/net/sync";
import { BlobDir, originalRel, Store } from "../../src/store/repo";
import { Secret } from "../../src/store/settings";
import { FakeApi, noteContent, noteId, noteIsDeleted, noteTitle, type Call } from "../kit/fakeApi";
import { arr, isObject, str, type Json, type JsonObject } from "../kit/json";
import { replyData, replyError } from "../kit/reply";
import { TempData } from "../kit/tempData";
import { Device, editElsewhere, must } from "./device";

const apis: FakeApi[] = [];
const devices: Device[] = [];

afterEach(() => {
  for (const d of devices.splice(0)) {
    d.close();
  }
  for (const a of apis.splice(0)) {
    a.stop();
  }
});

function startApi(): FakeApi {
  const a = FakeApi.start();
  apis.push(a);
  return a;
}

function device(api: FakeApi, token = ""): Device {
  const d = new Device(api, token);
  devices.push(d);
  return d;
}

function isPush(call: Call): boolean {
  return call.method === "POST" && call.path() === "/api/sync/push";
}

function isPull(call: Call): boolean {
  return call.method === "GET" && call.path() === "/api/sync/pull";
}

function pushedNotes(call: Call): JsonObject[] {
  return arr(call.json(), "notes").filter(isObject);
}

function remoteNote(id: string, title: string, content: string, at: string): JsonObject {
  return { id, title, content, isPinned: false, isDeleted: false, createdAt: at, updatedAt: at };
}

const PULLED = "2026-09-15T04:00:00.000Z";

function first<T>(xs: T[]): T {
  const x = xs[0];
  if (x === undefined) {
    throw new Error("expected an element");
  }
  return x;
}

test("the cache extension comes from an object store url or is bin", () => {
  expect(extFromUrl("http://h:9000/twozero2/files/a/original.PNG?X-Amz=1")).toBe("png");
  expect(extFromUrl("http://h/api/files/a/content")).toBe("bin");
  expect(extFromUrl("http://h/original./files/b/original.pdf")).toBe("pdf");
  expect(extFromUrl("")).toBe("bin");
});

test("the statements are the typescript ones", () => {
  const squash = (t: string): string => t.split(/\s+/).filter((w) => w.length > 0).join(" ");
  const root = join(import.meta.dir, "../../..");
  const ours = squash(readFileSync(join(root, "tui/src/net/sync.ts"), "utf8"));
  const push = squash(readFileSync(join(root, "shared/notesEngine/src/sync/push.ts"), "utf8"));
  const pull = squash(readFileSync(join(root, "shared/notesEngine/src/sync/pull.ts"), "utf8"));
  for (const s of [
    "UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?",
    "SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?",
    "UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?",
    "UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?",
    "UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?",
  ]) {
    expect(push).toContain(s);
    expect(ours).toContain(s);
  }
  for (const s of [
    "is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0 WHERE notes.dirty = 0",
    "updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0 WHERE files.dirty = 0 AND files.blob_dirty = 0",
    "SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0",
  ]) {
    expect(pull).toContain(s);
    expect(ours).toContain(s);
  }
});

test("an edit made while a push is in flight remains dirty and is not replaced by the acknowledgement", async () => {
  const api = startApi();
  const d = device(api);
  const note = d.create("A", "First");
  const db = d.dbPath();
  api.script(async (call) => {
    if (!isPush(call)) {
      return null;
    }
    const snapshot = first(pushedNotes(call));
    await editElsewhere(db, note.id, "Typed during upload");
    return replyData({ applied: { notes: 1, files: 0 }, notes: [snapshot] });
  });
  must(await d.push());
  expect(d.content(note.id)).toBe("Typed during upload");
  expect(d.pending()).toBe(1);
});

test("a local edit arriving between pull reads and its batch cannot be overwritten or skipped by the cursor", async () => {
  const api = startApi();
  const d = device(api);
  const note = d.create("A", "Original");
  d.exec("UPDATE notes SET dirty = 0 WHERE id = ?1", note.id);
  const remote = { id: note.id, title: note.title, content: "Remote edit", isPinned: false, isDeleted: false, createdAt: note.createdAt, updatedAt: note.updatedAt };
  api.script((call) => (isPull(call) ? replyData({ cursor: "9", notes: [remote], files: [] }) : null));
  must(
    await d.engine.pull(d.store, d.status, (store) => {
      store.db.prepare("UPDATE notes SET content = ?1, dirty = 1 WHERE id = ?2").run("Local edit", note.id);
    }),
  );
  expect(d.content(note.id)).toBe("Local edit");
  expect(d.cursor()).toBeNull();
});

test("failed sync keeps local changes and exposes an error until a successful retry", async () => {
  const api = startApi();
  const d = device(api);
  d.create("Offline", "Keep me");
  api.setDown(true);
  expect((await d.syncNow()).ok).toBe(false);
  expect(d.status.status).toBe("error");
  expect(d.status.errorKind).toBe("other");
  expect(d.status.errorLabel()).toBe("sync failed");
  expect(d.pending()).toBe(1);
  expect(d.status.lastSyncedAt).toBeNull();
  api.setDown(false);
  api.script((call) => {
    if (isPush(call)) {
      return replyData({ applied: { notes: 1, files: 0 }, notes: pushedNotes(call) });
    }
    if (isPull(call)) {
      return replyData({ cursor: "1", notes: [], files: [] });
    }
    return null;
  });
  must(await d.syncNow());
  expect(d.status.status).toBe("idle");
  expect(d.status.errorKind).toBeNull();
  expect(d.pending()).toBe(0);
  expect(d.status.lastSyncedAt).not.toBeNull();
  expect(d.cursor()).toBe("1");
});

test("a missing attachment leaves its metadata and blob queued instead of claiming successful upload", async () => {
  const api = startApi();
  const d = device(api);
  d.exec(
    "INSERT INTO files(id,name,ext,mime_type,size_bytes,created_at,updated_at,dirty,blob_dirty) VALUES ('missing','photo.png','png','image/png',12,'2026','2026',1,1)",
  );
  const r = await d.push();
  if (r.ok) {
    throw new Error("the push fails");
  }
  expect(syncErrorText(r.error)).toContain("missing from local storage");
  expect(api.calls().length).toBe(0);
  expect(d.pending()).toBe(1);
  expect(d.status.status).toBe("error");
});

test("an edit typed while an accepted push is in flight advances its base to the acknowledged revision", async () => {
  const api = startApi();
  const d = device(api);
  const desktopNote = remoteNote("desk", "places in nyc to visit", "Original", PULLED);
  api.script((call) => (isPull(call) ? replyData({ cursor: "1", notes: [desktopNote], files: [] }) : null));
  must(await d.pull());
  d.edit("desk", "First phone edit");
  const seen: JsonObject[] = [];
  const db = d.dbPath();
  api.script(async (call) => {
    if (!isPush(call)) {
      return null;
    }
    const notes = pushedNotes(call);
    seen.push(first(notes));
    if (seen.length === 1) {
      await editElsewhere(db, "desk", "Typed during upload");
    }
    return replyData({ applied: { notes: 1, files: 0 }, notes });
  });
  must(await d.push());
  expect(first(seen).baseUpdatedAt).toBe(PULLED);
  expect(d.pending()).toBe(1);
  must(await d.push());
  expect(seen[1]?.baseUpdatedAt).toBe(first(seen).updatedAt);
  expect(d.content("desk")).toBe("Typed during upload");
  expect(d.pending()).toBe(0);
});

test("an edit typed while a rejected push is in flight keeps its base so the server preserves the competing text", async () => {
  const api = startApi();
  const d = device(api);
  const seeded = remoteNote("desk", "A", "Original", PULLED);
  api.script((call) => (isPull(call) ? replyData({ cursor: "1", notes: [seeded], files: [] }) : null));
  must(await d.pull());
  d.edit("desk", "Phone edit");
  const seen: JsonObject[] = [];
  const db = d.dbPath();
  api.script(async (call) => {
    if (!isPush(call)) {
      return null;
    }
    const note = { ...first(pushedNotes(call)) };
    seen.push({ ...note });
    if (seen.length === 1) {
      await editElsewhere(db, "desk", "Typed during upload");
    }
    note.content = "Newer desktop text";
    note.updatedAt = "2030-01-01T00:00:00.000Z";
    return replyData({ applied: { notes: 0, files: 0 }, notes: [note] });
  });
  must(await d.push());
  expect(d.content("desk")).toBe("Typed during upload");
  must(await d.push());
  expect(seen[1]?.baseUpdatedAt).toBe(PULLED);
});

test("a note travels from one device to the server to another device and back", async () => {
  const api = startApi();
  const a = device(api);
  const b = device(api);
  const note = a.create("trip", "pack");
  must(await a.syncNow());
  expect([a.status.status, a.pending()]).toEqual(["idle", 0]);
  expect(noteContent(api.note(note.id) ?? { revision: 0, wire: {} })).toBe("pack");
  expect(a.text("SELECT base_updated_at FROM notes WHERE id = ?1", note.id)).toBe(note.updatedAt);
  expect(a.cursor()).toBe(String(api.revision()));
  must(await b.syncNow());
  expect(b.content(note.id)).toBe("pack");
  expect(b.titles()).toEqual(["trip"]);
  expect(b.pending()).toBe(0);
  b.edit(note.id, "pack, and a map");
  must(await b.syncNow());
  must(await a.syncNow());
  expect(a.content(note.id)).toBe("pack, and a map");
  expect(api.notes().length).toBe(1);
  const revision = String(api.revision());
  expect([a.cursor(), b.cursor()]).toEqual([revision, revision]);
});

test("a caught-up device asks only for what is newer than its cursor", async () => {
  const api = startApi();
  const d = device(api);
  api.seed(remoteNote("one", "one", "1", PULLED));
  must(await d.syncNow());
  api.seed(remoteNote("two", "two", "2", "2026-09-15T05:00:00.000Z"));
  must(await d.syncNow());
  expect(api.calls().filter(isPull).map((c) => c.url)).toEqual(["/api/sync/pull?cursor=0", "/api/sync/pull?cursor=1"]);
  expect(d.titles()).toEqual(["one", "two"]);
  expect(d.cursor()).toBe("2");
});

test("two devices editing the same note offline keep both texts as a conflict copy", async () => {
  const api = startApi();
  const a = device(api);
  const b = device(api);
  api.seed(remoteNote("shared", "plan", "Original", PULLED));
  must(await a.syncNow());
  must(await b.syncNow());
  a.edit("shared", "A's text");
  await Bun.sleep(5);
  b.edit("shared", "B's text");
  must(await a.syncNow());
  must(await b.syncNow());
  expect(noteContent(api.note("shared") ?? { revision: 0, wire: {} })).toBe("B's text");
  const copies = api.notes().filter((n) => noteTitle(n).startsWith("plan (conflict copy "));
  expect(copies.length).toBe(1);
  expect(api.notes().length).toBe(2);
  const copy = first(copies);
  expect(noteContent(copy)).toBe("A's text");
  must(await a.syncNow());
  for (const dev of [a, b]) {
    expect(dev.content("shared")).toBe("B's text");
    expect(dev.content(noteId(copy))).toBe("A's text");
    expect(dev.titles().length).toBe(2);
    expect(dev.pending()).toBe(0);
    expect(dev.cursor()).toBe(String(api.revision()));
  }
});

test("an older edit that loses to the server is kept locally as a conflict copy and pushed", async () => {
  const api = startApi();
  const d = device(api);
  api.seed(remoteNote("shared", "plan", "Original", PULLED));
  must(await d.syncNow());
  d.edit("shared", "Mine, written offline");
  api.seed(remoteNote("shared", "plan", "Theirs, newer", "2030-01-01T00:00:00.000Z"));
  must(await d.syncNow());
  expect(d.content("shared")).toBe("Theirs, newer");
  const copy = d.titles().find((t) => t.startsWith("plan (conflict copy "));
  if (copy === undefined) {
    throw new Error("a copy is kept");
  }
  const stamp = copy.slice("plan (conflict copy ".length).replace(/\)$/, "");
  expect(stamp.length).toBe(24);
  expect(stamp.includes(":") || stamp.includes(".")).toBe(false);
  expect(d.text("SELECT content FROM notes WHERE title = ?1", copy)).toBe("Mine, written offline");
  expect(d.number("SELECT is_public FROM notes WHERE title = ?1", copy)).toBe(0);
  expect(d.number("SELECT dirty FROM notes WHERE title = ?1", copy)).toBe(1);
  expect(d.status.status).toBe("pending");
  must(await d.syncNow());
  expect(d.pending()).toBe(0);
  expect(api.notes().length).toBe(2);
  expect(noteContent(api.note("shared") ?? { revision: 0, wire: {} })).toBe("Theirs, newer");
  expect(d.cursor()).toBe(String(api.revision()));
});

test("a delete travels as a tombstone and an edit against it is kept as a copy", async () => {
  const api = startApi();
  const a = device(api);
  const b = device(api);
  api.seed(remoteNote("gone", "draft", "Original", PULLED));
  api.seed(remoteNote("kept", "other", "Stays", PULLED));
  must(await a.syncNow());
  must(await b.syncNow());
  must(a.store.deleteNote("gone"));
  must(await a.syncNow());
  const gone = api.note("gone");
  expect(gone !== null && noteIsDeleted(gone)).toBe(true);
  expect(api.notes().length).toBe(2);
  must(await b.syncNow());
  expect(b.titles()).toEqual(["other"]);
  expect(b.number("SELECT is_deleted FROM notes WHERE id = ?1", "gone")).toBe(1);
  expect(b.pending()).toBe(0);
  const c = device(api);
  api.seed(remoteNote("late", "late", "Original", PULLED));
  must(await c.syncNow());
  c.edit("late", "Edited before the delete arrived");
  api.seed({ ...remoteNote("late", "late", "Original", "2030-01-01T00:00:00.000Z"), isDeleted: true });
  must(await c.syncNow());
  expect(c.content("late")).toBeNull();
  const copy = c.titles().find((t) => t.startsWith("late (conflict copy "));
  if (copy === undefined) {
    throw new Error("a copy");
  }
  expect(c.text("SELECT content FROM notes WHERE title = ?1", copy)).toBe("Edited before the delete arrived");
});

test("an attachment is uploaded before its row and downloaded by the other device", async () => {
  const api = startApi();
  const a = device(api);
  const b = device(api);
  const bytes = new TextEncoder().encode("\x89PNG not really");
  a.addFile("pic", "photo.png", "png", "image/png", bytes);
  must(await a.syncNow());
  expect(a.pending()).toBe(0);
  expect(api.blob("pic")).toEqual(bytes);
  expect(str(api.file("pic"), "name")).toBe("photo.png");
  expect(
    api
      .apiCalls()
      .filter((c) => c.method !== "GET")
      .map((c) => `${c.method} ${c.url}`),
  ).toEqual(["PUT /api/sync/files/pic/blob?ext=png&mime=image%2Fpng", "POST /api/sync/push"]);
  must(await b.syncNow());
  expect(b.text("SELECT name FROM files WHERE id = ?1", "pic")).toBe("photo.png");
  expect(b.number("SELECT storage_cached FROM files WHERE id = ?1", "pic")).toBe(1);
  expect(b.blobs().read(originalRel("pic", "bin"))).toEqual(bytes);
  expect(b.pending()).toBe(0);
});

test("the echo of a pushed file keeps its extension and its cached blob", async () => {
  const api = startApi();
  const a = device(api);
  const bytes = new TextEncoder().encode("%PDF-1.4 not really");
  a.addFile("doc", "pages.pdf", "pdf", "application/pdf", bytes);
  must(await a.syncNow());
  must(await a.syncNow());
  expect(api.apiCalls().some(isPull)).toBe(true);
  expect(a.text("SELECT ext FROM files WHERE id = ?1", "doc")).toBe("pdf");
  expect(a.blobs().read(originalRel("doc", "pdf"))).toEqual(bytes);
  expect(api.apiCalls().some((c) => c.path().endsWith("/content"))).toBe(false);
});

test("a download that fails is retried by the next pull even with no new delta", async () => {
  const api = startApi();
  const d = device(api);
  api.seedFile("doc", "notes.txt", "text/plain", new TextEncoder().encode("hello"), PULLED);
  api.script((call) => (call.path().endsWith("/content") ? replyError(500, "INTERNAL", "storage is down") : null));
  must(await d.syncNow());
  expect(d.number("SELECT storage_cached FROM files WHERE id = ?1", "doc")).toBe(0);
  expect(d.cursor()).toBe("1");
  api.clearScript();
  must(await d.syncNow());
  expect(d.number("SELECT storage_cached FROM files WHERE id = ?1", "doc")).toBe(1);
  expect(d.blobs().read(originalRel("doc", "bin"))).toEqual(new TextEncoder().encode("hello"));
});

test("a rejected token is a settings problem and the right one recovers without a restart", async () => {
  const api = startApi();
  api.requireToken("right-token");
  const d = device(api, "wrong-token");
  const note = d.create("A", "Keep me");
  const r = await d.syncNow();
  if (r.ok) {
    throw new Error("the server says 401");
  }
  expect(syncErrorKind(r.error)).toBe("token");
  expect(d.status.status).toBe("error");
  expect(d.status.errorLabel()).toBe("api token rejected");
  expect(d.pending()).toBe(1);
  expect(api.note(note.id)).toBeNull();
  expect(syncErrorText(r.error)).not.toContain("wrong-token");
  expect(JSON.stringify(r.error)).not.toContain("wrong-token");
  expect(Bun.inspect(d.engine)).not.toContain("wrong-token");
  expect(JSON.stringify(d.engine)).not.toContain("wrong-token");
  d.engine.api.setToken(new Secret("right-token"));
  must(await d.syncNow());
  expect([d.status.status, d.status.errorKind, d.pending()]).toEqual(["idle", null, 0]);
  expect(noteContent(api.note(note.id) ?? { revision: 0, wire: {} })).toBe("Keep me");
});

test("the token rides on every api call and an open server gets none", async () => {
  const api = startApi();
  api.seedFile("doc", "notes.txt", "text/plain", new TextEncoder().encode("hello"), PULLED);
  const withToken = device(api, "device-token");
  withToken.addFile("pic", "photo.png", "png", "image/png", new TextEncoder().encode("png"));
  withToken.create("A", "x");
  must(await withToken.syncNow());
  const calls = api.apiCalls();
  const paths = calls.map((c) => c.path());
  for (const p of ["/api/sync/files/pic/blob", "/api/sync/push", "/api/sync/pull", "/api/files/doc/content"]) {
    expect(paths).toContain(p);
  }
  for (const c of calls) {
    expect(c.authorization).toBe("Bearer device-token");
  }
  const before = api.apiCalls().length;
  const without = device(api);
  must(await without.syncNow());
  const after = api.apiCalls();
  expect(after.length).toBeGreaterThan(before);
  expect(after.slice(before).every((c) => c.authorization === null)).toBe(true);
});

test("a server off loopback is refused before a socket opens", async () => {
  const data = new TempData();
  const store = must(Store.open(data.dbPath()));
  must(store.createNote({ content: "x" }));
  const http = new HttpClient("loopbackOnly");
  const engine = new Engine(new ApiClient(http, PROD_API_URL, new Secret("device-token")), new BlobDir(join(data.path, "blobs")));
  const status = new StatusStore();
  const r = await engine.syncNow(store, status);
  if (r.ok) {
    throw new Error("refused");
  }
  expect(syncErrorText(r.error)).toContain("may only reach loopback");
  expect(http.requests()).toBe(0);
  expect(http.blocked().length).toBe(1);
  expect(first(http.blocked()).startsWith(PROD_API_URL)).toBe(true);
  expect(must(countPending(store))).toBe(1);
  expect(status.status).toBe("error");
  store.close();
  data.remove();
});

function populate(api: FakeApi, prefix: string): void {
  for (let i = 0; i < 5; i++) {
    api.seed(remoteNote(`${prefix}-${String(i)}`, `${prefix} ${String(i)}`, `body ${String(i)}`, PULLED));
  }
  api.seed({ ...remoteNote(`${prefix}-gone`, `${prefix} gone`, "trashed", PULLED), isDeleted: true });
  api.seedFile(`${prefix}-file`, "a.png", "image/png", new TextEncoder().encode("\x89PNG bytes"), PULLED);
}

function held(api: FakeApi): Json[] {
  return api
    .notes()
    .map((n) => n.wire)
    .sort((x, y) => (str(x, "id") < str(y, "id") ? -1 : str(x, "id") > str(y, "id") ? 1 : 0));
}

function writes(api: FakeApi): string[] {
  return api
    .calls()
    .filter((c) => c.method !== "GET")
    .map((c) => `${c.method} ${c.url}`);
}

test("the first sync of an empty device pulls everything and writes nothing", async () => {
  const api = startApi();
  populate(api, "srv");
  const before = held(api);
  const revision = api.revision();
  const d = device(api);
  for (let i = 0; i < 3; i++) {
    must(await d.syncNow());
  }
  expect(writes(api)).toEqual([]);
  expect(held(api)).toEqual(before);
  expect(api.revision()).toBe(revision);
  expect(d.titles()).toEqual(["srv 0", "srv 1", "srv 2", "srv 3", "srv 4"]);
  for (let i = 0; i < 5; i++) {
    expect(d.content(`srv-${String(i)}`)).toBe(`body ${String(i)}`);
  }
  expect(d.number("SELECT COUNT(*) FROM notes WHERE is_deleted = 1 AND dirty = 0 AND id = ?1", "srv-gone")).toBe(1);
  expect(d.number("SELECT storage_cached FROM files WHERE id = ?1", "srv-file")).toBe(1);
  expect(d.pending()).toBe(0);
  expect(d.cursor()).toBe(String(revision));
  const pulls = api.calls().filter(isPull).map((c) => c.url);
  expect(first(pulls).endsWith("/api/sync/pull?cursor=0")).toBe(true);
  expect((pulls[2] ?? "").endsWith(`/api/sync/pull?cursor=${String(revision)}`)).toBe(true);
});

async function deviceSyncedWith(old: FakeApi): Promise<Device> {
  populate(old, "old");
  for (let i = 0; i < 20; i++) {
    old.seed(remoteNote(`old-extra-${String(i)}`, `old extra ${String(i)}`, "x", PULLED));
  }
  const d = device(old);
  must(await d.syncNow());
  expect(d.cursor()).toBe(String(old.revision()));
  return d;
}

test("a device pointed at another server pulls everything that server holds", async () => {
  const old = startApi();
  const d = await deviceSyncedWith(old);
  const oldCalls = old.calls().length;
  const oldNotes = held(old);
  const fresh = startApi();
  populate(fresh, "new");
  const before = held(fresh);
  const revision = fresh.revision();
  expect(revision).toBeLessThan(old.revision());
  d.engine.api.setBase(fresh.url());
  must(await d.syncNow());
  must(await d.syncNow());
  for (let i = 0; i < 5; i++) {
    expect(d.content(`new-${String(i)}`)).toBe(`body ${String(i)}`);
  }
  expect(d.number("SELECT storage_cached FROM files WHERE id = ?1", "new-file")).toBe(1);
  expect(d.cursor()).toBe(String(revision));
  expect(writes(fresh)).toEqual([]);
  expect(held(fresh)).toEqual(before);
  expect(d.content("old-3")).toBe("body 3");
  expect(d.number("SELECT COUNT(*) FROM notes WHERE id LIKE ?1 AND dirty = 0", "old-%")).toBe(26);
  expect(d.pending()).toBe(0);
  expect(old.calls().length).toBe(oldCalls);
  expect(held(old)).toEqual(oldNotes);
  d.engine.api.setBase(old.url());
  must(await d.syncNow());
  expect(d.cursor()).toBe(String(old.revision()));
  expect(writes(old)).toEqual([]);
  expect(held(old)).toEqual(oldNotes);
  expect(d.content("new-0")).toBe("body 0");
});

test("a deletion still queued for the old server is not sent to the new one", async () => {
  const old = startApi();
  const d = await deviceSyncedWith(old);
  must(d.store.deleteNote("old-0"));
  expect(d.pending()).toBe(1);
  const oldCalls = old.calls().length;
  const fresh = startApi();
  populate(fresh, "new");
  fresh.seed(remoteNote("old-0", "old 0", "the new server's copy", "2026-09-16T04:00:00.000Z"));
  const before = held(fresh);
  d.engine.api.setBase(fresh.url());
  must(await d.syncNow());
  must(await d.syncNow());
  expect(writes(fresh)).toEqual([]);
  expect(held(fresh)).toEqual(before);
  const n = fresh.note("old-0");
  expect(n !== null && !noteIsDeleted(n)).toBe(true);
  expect(d.content("old-0")).toBe("the new server's copy");
  expect(d.number("SELECT is_deleted FROM notes WHERE id = ?1", "old-0")).toBe(0);
  expect(d.pending()).toBe(0);
  expect(old.calls().length).toBe(oldCalls);
  const o = old.note("old-0");
  expect(o !== null && !noteIsDeleted(o)).toBe(true);
});

test("an edit still queued for the old server reaches the new one without losing text there", async () => {
  const old = startApi();
  const d = await deviceSyncedWith(old);
  d.edit("old-1", "edited before the server changed");
  const written = d.create("written offline", "never uploaded");
  const oldCalls = old.calls().length;
  const fresh = startApi();
  populate(fresh, "new");
  fresh.seed(remoteNote("old-1", "old 1", "the new server's text", "2026-09-16T04:00:00.000Z"));
  const before = held(fresh);
  d.engine.api.setBase(fresh.url());
  must(await d.syncNow());
  must(await d.syncNow());
  expect(noteContent(fresh.note(written.id) ?? { revision: 0, wire: {} })).toBe("never uploaded");
  expect(noteContent(fresh.note("old-1") ?? { revision: 0, wire: {} })).toBe("edited before the server changed");
  const copies = fresh.notes().filter((n) => noteTitle(n).includes("(conflict copy"));
  expect(copies.length).toBe(1);
  expect(noteContent(first(copies))).toBe("the new server's text");
  expect(d.titles().some((t) => t.startsWith("old 1 (conflict copy"))).toBe(true);
  const after = held(fresh);
  for (const n of before.filter((x) => str(x, "id") !== "old-1")) {
    expect(after).toContainEqual(n);
  }
  expect(fresh.notes().every((n) => !noteIsDeleted(n) || noteId(n) === "new-gone")).toBe(true);
  expect(old.calls().length).toBe(oldCalls);
  expect(d.pending()).toBe(0);
});

const REQUIRED = ["id", "content", "createdAt", "updatedAt", "isDeleted"];

test("a pulled note missing a required field fails the pull and stores nothing", async () => {
  for (const f of REQUIRED) {
    const api = startApi();
    api.seed(remoteNote("kept", "Kept", "the whole text", PULLED));
    const d = device(api);
    must(await d.syncNow());
    const cursor = d.cursor();
    const rows = [remoteNote("kept", "Kept", "a newer text", "2026-09-16T04:00:00.000Z"), remoteNote("fresh", "Fresh", "new", "2026-09-16T04:00:00.000Z")].map((r) => {
      const copy: JsonObject = { ...r };
      delete copy[f];
      return copy;
    });
    api.script((call) => (isPull(call) ? replyData({ cursor: "99", notes: rows, files: [] }) : null));
    expect((await d.pull()).ok).toBe(false);
    expect(d.status.status).toBe("error");
    expect(d.status.errorLabel()).toBe("sync failed");
    expect(d.content("kept")).toBe("the whole text");
    expect(d.titles()).toEqual(["Kept"]);
    expect(d.number("SELECT COUNT(*) FROM notes WHERE ?1 = ?1", "")).toBe(1);
    expect(d.cursor()).toBe(cursor);
    expect(d.pending()).toBe(0);
    expect((await d.syncNow()).ok).toBe(false);
    expect(writes(api)).toEqual([]);
    api.clearScript();
    must(await d.syncNow());
    expect(d.status.status).toBe("idle");
    expect(d.content("kept")).toBe("the whole text");
  }
});

test("a push answer missing a required field leaves the edit queued and the text whole", async () => {
  for (const f of REQUIRED) {
    const api = startApi();
    const d = device(api);
    const note = d.create("Mine", "typed here");
    api.script((call) => {
      if (!isPush(call)) {
        return null;
      }
      const rows = pushedNotes(call).map((r) => {
        const copy: JsonObject = { ...r };
        delete copy[f];
        return copy;
      });
      return replyData({ applied: { notes: 1, files: 0 }, notes: rows });
    });
    expect((await d.push()).ok).toBe(false);
    expect(d.status.status).toBe("error");
    expect(d.content(note.id)).toBe("typed here");
    expect(d.titles()).toEqual(["Mine"]);
    expect(d.pending()).toBe(1);
    api.clearScript();
    must(await d.syncNow());
    expect(d.pending()).toBe(0);
    expect(noteContent(api.note(note.id) ?? { revision: 0, wire: {} })).toBe("typed here");
  }
});
