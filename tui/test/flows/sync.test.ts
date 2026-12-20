import { expect, test } from "bun:test";
import { countPending } from "../../src/net/sync";
import { noteAt } from "../../src/app/screens/list";
import { advance, answerSaves, click, ex, holdSaves, newNote, open, pages, screen, stored, text, titles, typeText, vim } from "../kit/drive";
import { FakeApi, noteContent, noteId, noteIsDeleted, noteTitle, noteUpdatedAt } from "../kit/fakeApi";
import type { JsonObject } from "../kit/json";
import { connect, Harness, net } from "../kit/harness";
import { cellOf } from "../kit/look";

const remote = (id: string, title: string, content: string, at: string): JsonObject => ({ id, title, content, isPinned: false, isDeleted: false, createdAt: at, updatedAt: at });
const serverTitles = (api: FakeApi): string[] => api.notes().filter((n) => !noteIsDeleted(n)).map(noteTitle);
const dirty = (h: Harness): number => {
  const r = countPending(h.store);
  return r.ok ? r.data : -1;
};
const pill = (h: Harness): string => {
  if (!h.app.sync.enabled) {
    return "";
  }
  const label = h.app.sync.label(h.now);
  return screen(h).includes(label) ? label : "";
};
const settleNet = async (h: Harness): Promise<void> => {
  for (let round = 0; round < 8; round++) {
    await net(h);
    advance(h, 0);
    if (h.syncPending.length === 0) {
      return;
    }
  }
};
const pass = async (h: Harness, ms: number): Promise<void> => {
  const end = h.now + ms;
  for (let d = h.app.nextDeadline(); d !== null && d <= end; d = h.app.nextDeadline()) {
    advance(h, Math.max(0, d - h.now));
    await settleNet(h);
  }
  advance(h, end - h.now);
  await settleNet(h);
};
const exNet = async (h: Harness, command: string): Promise<void> => {
  ex(h, command);
  await settleNet(h);
};
const live = async (api: FakeApi, h: Harness): Promise<void> => {
  connect(h, { testApiUrl: api.url() });
  await settleNet(h);
};
const withApi = async (body: (api: FakeApi) => Promise<void>): Promise<void> => {
  const api = FakeApi.start();
  try {
    await body(api);
  } finally {
    api.stop();
  }
};
const byTitle = (api: FakeApi, title: string): string => {
  const n = api.notes().find((x) => noteTitle(x) === title);
  return n === undefined ? "" : noteId(n);
};

test("a note written here reaches the server after the debounce", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30);
    await live(api, h);
    expect(pill(h)).toBe("synced · just now");
    expect(api.pushes().length).toBe(0);
    newNote(h);
    typeText(h, "buy oat milk");
    await pass(h, 800);
    expect(stored(h, "new note (1)")).toBe("buy oat milk");
    await pass(h, 500);
    expect(pill(h)).toBe("waiting to sync");
    expect(serverTitles(api)).toEqual([]);
    await pass(h, 1000);
    expect(serverTitles(api)).toEqual(["new note (1)"]);
    const first = api.notes()[0];
    expect(first === undefined ? "" : noteContent(first)).toBe("buy oat milk");
    expect(pill(h)).toBe("synced · just now");
    expect(dirty(h)).toBe(0);
    const before = api.pushes().length;
    typeText(h, " and bread");
    await pass(h, 800 + 1500);
    expect(api.pushes().length).toBe(before + 1);
    const again = api.notes()[0];
    expect(again === undefined ? "" : noteContent(again)).toBe("buy oat milk and bread");
  });
});

test("a note from another device arrives with the periodic pull or on sync now", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30, [["mine", "local"]]);
    await live(api, h);
    expect(serverTitles(api)).toEqual(["mine"]);
    api.seed(remote("remote-1", "from the phone", "hello", "2026-09-14T09:00:00.000Z"));
    expect(titles(h)).toEqual(["mine"]);
    await pass(h, 30_000);
    expect(titles(h)).toContain("from the phone");
    expect(screen(h)).toContain("from the phone");
    api.seed(remote("remote-2", "from the laptop", "hi", "2026-09-14T10:00:00.000Z"));
    await exNet(h, "sync");
    expect(screen(h)).toContain("from the laptop");
    api.seed(remote("remote-3", "from the tablet", "hey", "2026-09-14T11:00:00.000Z"));
    const [column, row] = cellOf(h, "synced");
    click(h, column, row);
    await settleNet(h);
    expect(screen(h)).toContain("from the tablet");
    expect(dirty(h)).toBe(0);
  });
});

test("a server that cannot be reached keeps the note here and a later run uploads it", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30);
    await live(api, h);
    api.setDown(true);
    newNote(h);
    typeText(h, "written offline");
    await pass(h, 800 + 1500);
    expect(pill(h)).toBe("can't reach server — on tailscale?");
    expect(stored(h, "new note (1)")).toBe("written offline");
    expect(dirty(h)).toBe(1);
    expect(serverTitles(api)).toEqual([]);
    const again = h.relaunch();
    await live(api, again);
    expect(pill(again)).toBe("can't reach server — on tailscale?");
    expect(dirty(again)).toBe(1);
    api.setDown(false);
    await exNet(again, "sync");
    expect(pill(again)).toBe("synced · just now");
    expect(serverTitles(api)).toEqual(["new note (1)"]);
    expect(dirty(again)).toBe(0);
  });
});

test("the pill says how long ago the last sync was", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30);
    await live(api, h);
    expect(pill(h)).toBe("synced · just now");
    api.setDown(true);
    await pass(h, 30_000);
    expect(pill(h)).toBe("can't reach server — on tailscale?");
    api.setDown(false);
    await pass(h, 30_000);
    expect(pill(h)).toBe("synced · just now");
  });
});

const conflictCopy = (h: Harness): string => {
  const copy = titles(h).find((t) => t.startsWith("plan (conflict copy "));
  if (copy === undefined) {
    throw new Error(`the typed text was dropped: ${titles(h).join(", ")}`);
  }
  return copy;
};

test("text edited on two devices is kept twice and the copy shows in the list", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30, [["plan", "draft"]]);
    await live(api, h);
    const first = api.notes()[0];
    const id = first === undefined ? "" : noteId(first);
    const theirs = remote(id, "plan", "their rewrite", "2030-01-01T00:00:00.000Z");
    theirs.createdAt = first === undefined ? "" : noteUpdatedAt(first);
    api.seed(theirs);
    open(h, "plan");
    vim(h, "imy edit <Esc>");
    await pass(h, 800 + 1500);
    expect(titles(h).length).toBe(2);
    const copy = conflictCopy(h);
    expect(stored(h, "plan")).toBe("their rewrite");
    expect(stored(h, copy)).toBe("my edit draft");
    expect(text(h)).toBe("their rewrite");
    vim(h, "Q");
    expect(screen(h)).toContain("plan (conflict copy");
    const server = api.note(id);
    expect(server === null ? null : noteContent(server)).toBe("their rewrite");
    expect(dirty(h)).toBe(1);
    expect(pill(h)).toBe("waiting to sync");
    await pass(h, 30_000);
    expect(serverTitles(api)).toEqual(["plan", copy]);
    expect(dirty(h)).toBe(0);
    expect(pill(h)).toBe("synced · just now");
  });
});

test("a note deleted on another device leaves the list", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30, [["keep", "a"], ["drop", "b"]]);
    await live(api, h);
    api.seed({ ...remote(byTitle(api, "drop"), "drop", "b", "2030-01-01T00:00:00.000Z"), isDeleted: true });
    await exNet(h, "sync");
    expect(titles(h)).toEqual(["keep"]);
    expect(screen(h)).not.toContain("drop");
    expect(dirty(h)).toBe(0);
  });
});

test("text typed into a note as its deletion arrives is kept as a conflict copy", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30, [["keep", "a"], ["plan", "milk"]]);
    await live(api, h);
    const plan = byTitle(api, "plan");
    open(h, "plan");
    vim(h, "A");
    api.seed({ ...remote(plan, "plan", "milk", "2030-01-01T00:00:00.000Z"), isDeleted: true });
    await pass(h, 29_700);
    typeText(h, " and eggs");
    expect(stored(h, "plan")).toBe("milk");
    await pass(h, 300);
    expect(titles(h)).not.toContain("plan");
    const copy = conflictCopy(h);
    expect(stored(h, copy)).toBe("milk and eggs");
    expect(text(h)).toBe("milk and eggs");
    expect(screen(h)).toContain("deleted on another device");
    vim(h, "A!<Esc>");
    await pass(h, 800);
    expect(stored(h, copy)).toBe("milk and eggs!");
    await pass(h, 30_000);
    expect(serverTitles(api)).toEqual(["keep", copy]);
    const gone = api.note(plan);
    expect(gone !== null && noteIsDeleted(gone)).toBe(true);
    const kept = api.notes().find((n) => noteTitle(n) === copy);
    expect(kept === undefined ? "" : noteContent(kept)).toBe("milk and eggs!");
    expect(dirty(h)).toBe(0);
    expect(titles(h).length).toBe(2);
  });
});

test("an open note with nothing unsaved closes without a copy when it is deleted elsewhere", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(100, 30, [["keep", "a"], ["plan", "milk"]]);
    await live(api, h);
    const plan = byTitle(api, "plan");
    open(h, "plan");
    api.seed({ ...remote(plan, "plan", "milk", "2030-01-01T00:00:00.000Z"), isDeleted: true });
    await exNet(h, "sync");
    expect(titles(h)).toEqual(["keep"]);
    expect(pages(h)).toEqual(["list"]);
    expect(dirty(h)).toBe(0);
    expect(serverTitles(api)).toEqual(["keep"]);
  });
});

test("nothing is sent and no pill is drawn until sync is started", () => {
  const h = Harness.withNotes(100, 30, [["mine", "local"]]);
  ex(h, "sync");
  advance(h, 60_000);
  expect(h.syncSent).toEqual([]);
  expect(pill(h)).toBe("");
});

test("text saved on leaving the editor as its deletion arrives is kept as a conflict copy", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(140, 30, [["keep", "a"], ["plan", "milk"]]);
    await live(api, h);
    const plan = byTitle(api, "plan");
    open(h, "plan");
    vim(h, "A and eggs<Esc>");
    holdSaves(h);
    vim(h, "Q");
    expect(pages(h)).toEqual(["list"]);
    expect(stored(h, "plan")).toBe("milk");
    api.seed({ ...remote(plan, "plan", "milk", "2030-01-01T00:00:00.000Z"), isDeleted: true });
    await pass(h, 30_000);
    answerSaves(h);
    expect(titles(h)).not.toContain("plan");
    const copy = conflictCopy(h);
    expect(stored(h, copy)).toBe("milk and eggs");
    expect(pages(h)).toEqual(["list"]);
    expect(noteAt(h.app, h.app.list.selected)?.title).toBe(copy);
    await pass(h, 30_000);
    expect(serverTitles(api)).toContain(copy);
    const gone = api.note(plan);
    expect(gone !== null && noteIsDeleted(gone)).toBe(true);
    expect(titles(h).filter((t) => t.includes("conflict copy")).length).toBe(1);
  });
});
