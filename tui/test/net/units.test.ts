import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { DEFAULT_INTERVAL_MS, PUSH_DEBOUNCE_MS, Scheduler } from "../../src/net/scheduler";
import { StatusStore } from "../../src/net/status";
import { noteToWire, PullResponse, PushResponse, SyncFilePullWire, SyncNoteWire, type SyncFilePush } from "../../src/net/wire";
import { parseIso } from "../kit/reply";

function counted(store: StatusStore): { seen: () => number; id: number } {
  let n = 0;
  const id = store.subscribe(() => {
    n += 1;
  });
  return { seen: () => n, id };
}

test("notifies subscribers when progress changes, not only the coarse status", () => {
  const store = new StatusStore();
  const { seen, id } = counted(store);
  store.set("pulling", null);
  store.setProgress({ done: 3, total: 10 });
  expect(store.progress).toEqual({ done: 3, total: 10 });
  expect(seen()).toBe(2);
  store.setProgress({ done: 3, total: 10 });
  expect(seen()).toBe(2);
  store.unsubscribe(id);
  store.set("idle", null);
  expect(seen()).toBe(2);
});

test("drops the counter when the run ends so a stale count never lingers", () => {
  const store = new StatusStore();
  store.set("pulling", null);
  store.setProgress({ done: 24, total: 126 });
  store.set("idle", null);
  expect(store.progress).toBeNull();
  expect(store.status).toBe("idle");
});

test("remembers when the last good sync finished", () => {
  const store = new StatusStore();
  const before = store.lastSyncedAt;
  store.markSynced(1_700_000_000_000);
  expect(store.lastSyncedAt).toBe(1_700_000_000_000);
  expect(store.lastSyncedAt).not.toBe(before);
});

test("keeps why a run failed and a rejected api token reads as such", () => {
  const store = new StatusStore();
  const { seen, id } = counted(store);
  store.set("error", null);
  expect(store.errorKind).toBe("other");
  expect(store.errorLabel()).toBe("sync failed");
  store.set("error", "token");
  expect(store.errorKind).toBe("token");
  expect(store.errorLabel()).toBe("api token rejected");
  expect(seen()).toBe(2);
  store.set("idle", "token");
  expect(store.errorKind).toBeNull();
  expect(store.errorLabel()).toBeNull();
  store.unsubscribe(id);
});

test("the status at launch is pending", () => {
  expect(new StatusStore().status).toBe("pending");
});

test("the scheduler constants are the typescript ones", () => {
  const source = readFileSync(join(import.meta.dir, "../../../shared/notesEngine/src/sync/scheduler.ts"), "utf8");
  expect(source).toContain(`const PUSH_DEBOUNCE_MS = ${String(PUSH_DEBOUNCE_MS)}`);
  expect(source).toContain("const DEFAULT_INTERVAL_MS = 30 * 1000");
  expect(DEFAULT_INTERVAL_MS).toBe(30_000);
});

test("starting runs once now and then every interval", () => {
  const s = new Scheduler();
  expect(s.nextDeadline()).toBeNull();
  expect(s.start(100)).toBe(true);
  expect(s.nextDeadline()).toBe(30_100);
  s.finished();
  expect(s.tick(30_099)).toBe(false);
  expect(s.tick(30_100)).toBe(true);
  expect(s.nextDeadline()).toBe(60_100);
  s.stop();
  expect(s.nextDeadline()).toBeNull();
});

test("a burst of writes is one push after the last of them", () => {
  const s = new Scheduler();
  expect(s.kickPush(0)).toBe(true);
  expect(s.kickPush(1000)).toBe(true);
  expect(s.nextDeadline()).toBe(2500);
  expect(s.tick(1500)).toBe(false);
  expect(s.tick(2500)).toBe(true);
  expect(s.nextDeadline()).toBeNull();
});

test("a request during a run is served by that run", () => {
  const s = new Scheduler();
  expect(s.syncNow()).toBe(true);
  expect(s.syncNow()).toBe(false);
  expect(s.kickPush(0)).toBe(false);
  expect(s.tick(1500)).toBe(false);
  expect(s.nextDeadline()).toBeNull();
  s.finished();
  expect(s.syncNow()).toBe(true);
});

test("the json names are the typescript ones", () => {
  const note = noteToWire({
    baseUpdatedAt: null,
    id: "n",
    title: "t",
    content: "c",
    isPinned: true,
    isPublic: false,
    isDeleted: false,
    createdAt: "2026-01-01T00:00:00.000Z",
    updatedAt: "2026-01-02T00:00:00.000Z",
  });
  expect(JSON.stringify({ clientTime: "now", notes: [note], files: [] })).toBe(
    `{"clientTime":"now","notes":[{"baseUpdatedAt":null,"id":"n","title":"t","content":"c","isPinned":true,"isPublic":false,"isDeleted":false,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-02T00:00:00.000Z"}],"files":[]}`,
  );
  const file: SyncFilePush = { id: "f", name: "", ext: "pdf", mimeType: "", sizeBytes: 0, hasThumbnail: true, isPinned: false, isDeleted: false, createdAt: "", updatedAt: "" };
  const keys = Object.keys(file);
  for (const k of ["id", "name", "ext", "mimeType", "sizeBytes", "hasThumbnail", "isPinned", "isDeleted", "createdAt", "updatedAt"]) {
    expect(keys).toContain(k);
  }
});

test("a sparse or older answer still parses", () => {
  const pull = PullResponse.parse(
    JSON.parse(
      `{"serverTime":"2026-01-01T00:00:00Z","notes":[{"id":"a","content":"x","isDeleted":false,"createdAt":"c","updatedAt":"u","extra":1}],"files":[{"id":"f","name":"a.png","mimeType":"image/png","sizeBytes":3,"url":"http://h/api/files/f/content","isDeleted":true,"createdAt":"c","updatedAt":"u"}]}`,
    ),
  );
  expect(pull.cursor).toBeNull();
  expect(pull.notes[0]?.title).toBeNull();
  expect(pull.notes[0]?.isPinned).toBe(false);
  expect(pull.notes[0]?.isPublic).toBe(false);
  expect(pull.files[0]?.thumbnailUrl).toBeNull();
  expect(pull.files[0]?.isDeleted).toBe(true);
  expect(pull.files[0]?.isPinned).toBe(false);
  const push = PushResponse.parse(JSON.parse(`{"serverTime":"t","applied":{"notes":1,"files":0}}`));
  expect(push.applied).toEqual({ notes: 1, files: 0 });
  expect(push.notes).toBeNull();
  expect(PushResponse.parse({}).applied).toBeNull();
});

function without(object: string, f: string): unknown {
  const parsed: unknown = JSON.parse(object);
  if (typeof parsed !== "object" || parsed === null) {
    return parsed;
  }
  return Object.fromEntries(Object.entries(parsed).filter(([k]) => k !== f));
}

test("a row missing a required field is an error and never an empty value", () => {
  const note = `{"id":"a","title":"t","content":"x","isPinned":false,"isPublic":false,"isDeleted":false,"createdAt":"c","updatedAt":"u"}`;
  expect(SyncNoteWire.safeParse(JSON.parse(note)).success).toBe(true);
  for (const f of ["id", "content", "isDeleted", "createdAt", "updatedAt"]) {
    expect(SyncNoteWire.safeParse(without(note, f)).success).toBe(false);
  }
  for (const f of ["title", "isPinned", "isPublic"]) {
    expect(SyncNoteWire.safeParse(without(note, f)).success).toBe(true);
  }
  expect(SyncNoteWire.safeParse(JSON.parse(note.replace(`"x"`, "null"))).success).toBe(false);
  const file = `{"id":"f","name":"a.png","mimeType":"image/png","sizeBytes":3,"url":"http://h/api/files/f/content","thumbnailUrl":null,"isPinned":false,"isDeleted":false,"createdAt":"c","updatedAt":"u"}`;
  expect(SyncFilePullWire.safeParse(JSON.parse(file)).success).toBe(true);
  for (const f of ["id", "name", "mimeType", "sizeBytes", "url", "isDeleted", "createdAt", "updatedAt"]) {
    expect(SyncFilePullWire.safeParse(without(file, f)).success).toBe(false);
  }
  const pull = `{"cursor":"4","serverTime":"t","notes":[],"files":[]}`;
  expect(PullResponse.safeParse(JSON.parse(pull)).success).toBe(true);
  for (const f of ["notes", "files"]) {
    expect(PullResponse.safeParse(without(pull, f)).success).toBe(false);
  }
});

test("fake api timestamps compare like Date.parse", () => {
  expect(parseIso("1970-01-01T00:00:00.000Z")).toBe(0);
  expect(parseIso("2026-09-15T04:00:00.000Z")).toBe(parseIso("2026-09-15T04:00:00Z"));
  expect(parseIso("2026-09-15T04:00:00.5Z") - parseIso("2026-09-15T04:00:00Z")).toBe(500);
  expect(parseIso("2026-09-15T04:00:00.123456Z") - parseIso("2026-09-15T04:00:00Z")).toBe(123);
  expect(new Date(parseIso("2030-02-28T23:59:59.999Z")).toISOString()).toBe("2030-02-28T23:59:59.999Z");
  expect(parseIso("not a time")).toBe(0);
});
