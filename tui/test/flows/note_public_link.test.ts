import { expect, test } from "bun:test";
import { LINK_COPIED, NOTE_NOT_PUBLIC } from "../../src/core/shareLinks";
import { noteAt } from "../../src/app/screens/list";
import { advance, alt, backToList, chord, ex, key, open, pages, runCommand, screen, text, titles, typeText, vim } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { blocked, connect, Harness, net, type Env } from "../kit/harness";

const isPublic = (h: Harness, title: string): number => {
  const row = h.store.db.query<{ is_public: number }, [string]>("SELECT is_public FROM notes WHERE title = ?1").get(title);
  return row?.is_public ?? -1;
};
const publishes = (h: Harness): boolean[] => h.sent.flatMap((r) => (r.t === "setPublic" ? [r.on] : []));
const lastToast = (h: Harness): string | null => h.app.shell.toasts.at(-1)?.text ?? null;
const sharePopup = (h: Harness): [string, number] | null => {
  const p = h.app.shell.popup;
  return p !== null && p.t === "share" ? [p.menu.id, p.menu.selected] : null;
};
const serverPublic = (api: FakeApi, id: string): unknown => api.note(id)?.wire.isPublic;

const pass = async (h: Harness, ms: number): Promise<void> => {
  advance(h, ms);
  await net(h);
  advance(h, 0);
  await net(h);
};

const selectRow = (h: Harness, title: string): void => {
  let row = -1;
  for (let r = 0; r < h.app.listLen() && row === -1; r++) {
    row = noteAt(h.app, r)?.title === title ? r : -1;
  }
  if (row === -1) {
    throw new Error(`${title} is not in the list: ${titles(h).join(", ")}`);
  }
  backToList(h);
  key(h, "home");
  for (let i = 0; i < row; i++) {
    key(h, "down");
  }
};

const withApi = async (body: (api: FakeApi) => Promise<void>): Promise<void> => {
  const api = FakeApi.start();
  try {
    await body(api);
  } finally {
    api.stop();
  }
};

const pinned = (api: FakeApi): Env => ({ testApiUrl: api.url() });

test("a note is private until published and only then opens in the browser", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(120, 40, [["Shared subject", "body"]]);
    connect(h, pinned(api));
    await net(h);
    open(h, "Shared subject");
    const id = h.app.note?.id ?? "";
    expect(isPublic(h, "Shared subject")).toBe(0);
    runCommand(h, "note.open_in_browser");
    expect(h.opened).toEqual([]);
    expect(lastToast(h)).toBe(NOTE_NOT_PUBLIC);
    ex(h, "share");
    expect(h.app.shell.popup?.t).toBe("share");
    key(h, "p");
    expect(isPublic(h, "Shared subject")).toBe(1);
    expect(pages(h)).toEqual(["list", "Shared subject"]);
    expect(screen(h)).toContain("the note is public");
    key(h, "esc");
    runCommand(h, "note.open_in_browser");
    expect(h.opened).toEqual([`${api.url()}/share/note/${id}`]);
    await pass(h, 2_000);
    expect(serverPublic(api, id)).toBe(true);
    expect(blocked(h)).toEqual([]);
    expect(publishes(h)).toEqual([true]);
  });
});

test("unpublishing is the same one step and copy link follows the flag", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(120, 40, [["Shared subject", "body"]]);
    connect(h, pinned(api));
    await net(h);
    open(h, "Shared subject");
    const id = h.app.note?.id ?? "";
    ex(h, "link");
    expect(h.copied).toEqual([]);
    expect(h.app.shell.toasts.at(-1)?.kind).toBe("error");
    ex(h, "unshare");
    expect(publishes(h)).toEqual([]);
    ex(h, "share");
    key(h, "p");
    key(h, "esc");
    ex(h, "link");
    expect(h.copied).toEqual([`${api.url()}/share/note/${id}`]);
    expect(lastToast(h)).toBe(LINK_COPIED);
    ex(h, "unshare");
    expect(isPublic(h, "Shared subject")).toBe(0);
    await pass(h, 2_000);
    expect(serverPublic(api, id)).toBe(false);
    expect(publishes(h)).toEqual([true, false]);
  });
});

test("nothing else publishes a note", async () => {
  await withApi(async (api) => {
    const h = Harness.withNotes(120, 40, [["Shared subject", "body"], ["Other", "x"]]);
    connect(h, pinned(api));
    await net(h);
    open(h, "Shared subject");
    typeText(h, "more text");
    await pass(h, 2_000);
    alt(h, "e");
    key(h, "esc");
    selectRow(h, "Other");
    key(h, "y");
    key(h, "y");
    ex(h, "sync");
    await pass(h, 2_000);
    expect(publishes(h)).toEqual([]);
    expect(isPublic(h, "Shared subject")).toBe(0);
    expect(api.notes().every((n) => n.wire.isPublic === false)).toBe(true);
  });
});

test("shift s shares from the editor and the list and the marks follow", async () => {
  await withApi(async (api) => {
    api.requireToken("share-token");
    const h = Harness.withNotes(120, 40, [["Shared subject", "body"], ["Other", "x"]]);
    connect(h, { ...pinned(api), apiToken: "share-token" });
    await net(h);
    const row = (s: string, title: string): string => s.split("\n").find((l) => l.includes(title)) ?? "";
    const titleAt = (line: string): string => [...line].slice(2).join("");
    let s = screen(h);
    expect(titleAt(row(s, "Shared subject")).startsWith("Shared subject")).toBe(true);
    expect(titleAt(row(s, "Other")).startsWith("Other")).toBe(true);
    expect(!s.includes("\u{f023}") && !s.includes("\u{f0ac}")).toBe(true);
    selectRow(h, "Shared subject");
    chord(h, "S", { shift: true });
    const id = h.app.notes.find((n) => n.title === "Shared subject")?.id ?? "";
    expect(sharePopup(h)).toEqual([id, 0]);
    s = screen(h);
    expect(s.includes("share · Shared subject") && s.includes("private · only your devices")).toBe(true);
    expect(s.includes("p  make public") && s.includes("e  export as pdf")).toBe(true);
    expect(s).not.toContain("open in browser");
    key(h, "enter");
    expect(isPublic(h, "Shared subject")).toBe(1);
    s = screen(h);
    expect(s.includes("public · anyone with the link") && s.includes("p  make private")).toBe(true);
    expect(s).toContain("o  open in browser");
    key(h, "j");
    key(h, "enter");
    expect(h.app.shell.popup).toBeNull();
    expect(h.opened).toEqual([`${api.url()}/share/note/${id}`]);
    s = screen(h);
    expect(row(s, "Shared subject")).toContain(" Shared subject");
    expect(!s.includes("\u{f023}") && !s.includes("\u{f0ac}")).toBe(true);
    await pass(h, 2_000);
    expect(serverPublic(api, id)).toBe(true);
    const pushes = api.calls().filter((c) => c.path() === "/api/sync/push");
    expect(pushes.length).toBeGreaterThan(0);
    expect(pushes.every((c) => c.authorization === "Bearer share-token")).toBe(true);
    open(h, "Shared subject");
    expect(screen(h).split("\n")[0]).toContain("‹ notes  \u{f0ac} Shared subject");
    vim(h, "S");
    expect(sharePopup(h)?.[0]).toBe(id);
    expect(text(h)).toBe("body");
    key(h, "p");
    expect(isPublic(h, "Shared subject")).toBe(0);
    key(h, "esc");
    expect(screen(h).split("\n")[0]).toContain("‹ notes  \u{f023} Shared subject");
    vim(h, "S");
    key(h, "e");
    expect(h.app.shell.popup).toBeNull();
    const prompt = h.app.export.prompt;
    expect(prompt?.noteId).toBe(id);
    expect(prompt?.path.endsWith("Shared subject.pdf")).toBe(true);
    key(h, "esc");
    vim(h, "ccnew<Esc>");
    expect(text(h)).toBe("new");
    await pass(h, 10_000);
    expect(serverPublic(api, id)).toBe(false);
    expect(publishes(h)).toEqual([true, false]);
    expect(blocked(h)).toEqual([]);
  });
});
