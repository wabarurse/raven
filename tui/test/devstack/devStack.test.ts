import { expect, test } from "bun:test";
import { REVISION_CURSOR } from "../../src/store/repo";
import { Secret } from "../../src/store/settings";
import { DEV_STACK_SET, Device, DevStack, isOnThisMachine, titled, unique } from "../kit/devStack";

const stackTest = test.if(DEV_STACK_SET);
const pause = (): Promise<void> => Bun.sleep(5);

test("only a loopback origin is a dev stack", () => {
  for (const url of ["http://127.0.0.1:8080", "http://localhost:1", "http://[::1]:49152"]) {
    expect(isOnThisMachine(url)).toBe(true);
  }
  for (const url of ["https://127.0.0.1:8080", "http://127.0.0.1.example.com:80", "http://127.0.0.1:80@example.com", "http://localhost:80/x", "http://localhost:", "http://10.0.0.171:8080", "https://example.com"]) {
    expect(isOnThisMachine(url)).toBe(false);
  }
});

stackTest("a note travels from the terminal engine to the server to the TypeScript engine and back", async () => {
  const stack = new DevStack();
  const me = new Device(stack);
  const second = stack.secondDevice();
  const title = unique("trip");
  const id = me.create(title, "pack");
  await me.sync();
  expect([me.status.status, me.pending()]).toEqual(["idle", 0]);
  expect(Number(me.store.syncState(REVISION_CURSOR) ?? "0")).toBeGreaterThan(0);
  let state = second.sync();
  const theirs = state.notes.find((n) => n.id === id);
  expect([theirs?.title, theirs?.content]).toEqual([title, "pack"]);
  expect(state.pending).toBe(0);
  state = second.run([{ op: "update", id, content: "pack, and a map" }, { op: "sync" }]);
  expect(state.pending).toBe(0);
  await me.sync();
  expect(me.content(id)).toBe("pack, and a map");
  expect(me.pending()).toBe(0);
  expect(me.notesTitled(title)).toEqual([[title, "pack, and a map"]]);
  expect(titled(second.sync(), title)).toEqual([[title, "pack, and a map"]]);
  me.close();
}, 60_000);

const assertCopies = (notes: [string, string][], title: string, winner: string, copy: string): void => {
  expect(notes.length).toBe(2);
  expect(notes[0]).toEqual([title, winner]);
  expect(notes[1]?.[0].startsWith(`${title} (conflict copy `)).toBe(true);
  expect(notes[1]?.[1]).toBe(copy);
};

stackTest("both engines editing offline keep both texts and the newer one wins the note", async () => {
  const stack = new DevStack();
  const me = new Device(stack);
  const second = stack.secondDevice();
  const title = unique("plan");
  const id = me.create(title, "Original");
  await me.sync();
  second.sync();
  me.edit(id, "the terminal's text");
  await me.sync();
  await pause();
  const state = second.run([{ op: "update", id, content: "the second device's text" }, { op: "sync" }]);
  expect(state.pending).toBe(0);
  await me.sync();
  assertCopies(me.notesTitled(title), title, "the second device's text", "the terminal's text");
  assertCopies(titled(state, title), title, "the second device's text", "the terminal's text");
  expect(me.pending()).toBe(0);
  me.close();
}, 60_000);

stackTest("an older edit from the terminal never replaces the server's text and is kept as a copy", async () => {
  const stack = new DevStack();
  const me = new Device(stack);
  const second = stack.secondDevice();
  const title = unique("list");
  const id = me.create(title, "Original");
  await me.sync();
  second.sync();
  me.edit(id, "written offline in the terminal");
  await pause();
  second.run([{ op: "update", id, content: "newer, from the second device" }, { op: "sync" }]);
  await me.sync();
  expect(me.content(id)).toBe("newer, from the second device");
  await me.sync();
  expect(me.pending()).toBe(0);
  const state = second.sync();
  expect(state.pending).toBe(0);
  assertCopies(me.notesTitled(title), title, "newer, from the second device", "written offline in the terminal");
  assertCopies(titled(state, title), title, "newer, from the second device", "written offline in the terminal");
  me.close();
}, 60_000);

const isDeleted = (me: Device, id: string): number | null => me.store.db.query<{ is_deleted: number }, [string]>("SELECT is_deleted FROM notes WHERE id = ?1").get(id)?.is_deleted ?? null;

stackTest("deletes and restores travel both ways as tombstones", async () => {
  const stack = new DevStack();
  const me = new Device(stack);
  const second = stack.secondDevice();
  const first = unique("draft");
  const other = unique("keeper");
  const id = me.create(first, "to be deleted");
  const kept = me.create(other, "stays");
  await me.sync();
  expect(second.sync().notes.some((n) => n.id === id)).toBe(true);
  me.store.deleteNote(id);
  await me.sync();
  let state = second.sync();
  expect(state.notes.some((n) => n.id === id)).toBe(false);
  expect(state.trash.find((n) => n.id === id)?.content).toBe("to be deleted");
  expect(state.notes.some((n) => n.id === kept)).toBe(true);
  second.run([{ op: "restore", id }, { op: "sync" }]);
  await me.sync();
  expect(me.content(id)).toBe("to be deleted");
  expect(isDeleted(me, id)).toBe(0);
  state = second.run([{ op: "delete", id: kept }, { op: "sync" }]);
  await me.sync();
  expect(me.content(kept)).toBeNull();
  expect(isDeleted(me, kept)).toBe(1);
  expect(me.pending()).toBe(0);
  expect(me.notesTitled(first).length).toBe(1);
  me.close();
}, 60_000);

stackTest("attachments travel both ways byte for byte", async () => {
  const stack = new DevStack();
  const me = new Device(stack);
  const second = stack.secondDevice();
  const mine = new Uint8Array([...Array.from({ length: 256 }, (_, i) => i), ...new TextEncoder().encode("from the terminal")]);
  const made = me.store.createFileFromBytes(me.engine.blobs, "terminal.png", "image/png", mine);
  if (!made.ok) {
    throw new Error("creates");
  }
  await me.sync();
  expect(me.pending()).toBe(0);
  let state = second.sync();
  const theirs = state.files.find((f) => f.id === made.data);
  expect(theirs?.name).toBe("terminal.png");
  expect(Buffer.from(theirs?.base64 ?? "", "base64").equals(Buffer.from(mine))).toBe(true);
  const other = new Uint8Array([...Array.from({ length: 256 }, (_, i) => 255 - i), ...new TextEncoder().encode("from the second device")]);
  state = second.run([{ op: "attach", name: "second.pdf", mime: "application/pdf", base64: Buffer.from(other).toString("base64") }, { op: "sync" }]);
  expect(state.pending).toBe(0);
  const theirId = state.created[0] ?? "";
  await me.sync();
  expect(Buffer.from(me.cached(theirId) ?? new Uint8Array()).equals(Buffer.from(other))).toBe(true);
  await me.sync();
  expect(me.store.db.query<{ storage_cached: number }, [string]>("SELECT storage_cached FROM files WHERE id = ?1").get(theirId)?.storage_cached).toBe(1);
  expect(me.pending()).toBe(0);
  me.close();
}, 60_000);

stackTest("the real server rejects a wrong token and nothing is lost or written", async () => {
  const stack = new DevStack();
  const me = new Device(stack, "not-the-token");
  const title = unique("locked out");
  const id = me.create(title, "kept here");
  const r = await me.engine.syncNow(me.store, me.status);
  expect(r.ok).toBe(false);
  expect(me.status.status).toBe("error");
  expect(me.status.errorLabel()).toBe("api token rejected");
  expect(me.pending()).toBe(1);
  expect(stack.secondDevice().sync().notes.some((n) => n.id === id)).toBe(false);
  me.engine.api.setToken(new Secret(stack.token));
  await me.sync();
  expect(me.pending()).toBe(0);
  expect(stack.secondDevice().sync().notes.some((n) => n.id === id)).toBe(true);
  me.close();
}, 60_000);
