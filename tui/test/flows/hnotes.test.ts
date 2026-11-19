import { afterEach, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { hnoteAt } from "../../src/app/screens/list";
import { EMPTY_HNOTES } from "../../src/app/screens/listView";
import { ATTACH_VIEWER, HNOTE, LIST } from "../../src/app/screens/ids";
import { top, viewerOpen } from "../../src/app/shell/pages";
import { hnoteLabel } from "../../src/net/remote";
import { advance, backToList, chord, click, event, key, screen, typeText } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { coloured } from "../kit/files";
import { graphCell, graphNodes } from "../kit/graph";
import { connect, Harness, net } from "../kit/harness";
import { cellIn, explorerText } from "../kit/hnotes";
import { cellOf, region } from "../kit/look";
import { writtenPagePng } from "../kit/pages";
import { replyError } from "../kit/reply";

export const PREVIEW_PATH = "/api/hnotes/hn-a/pages/p1/blobs/preview";
export const PAPER: [number, number, number] = [225, 236, 228];
export const INK: [number, number, number] = [24, 28, 40];
const pagePng = (): Uint8Array => writtenPagePng(612, 792);

const apis: FakeApi[] = [];
afterEach(() => {
  for (const a of apis.splice(0)) {
    a.stop();
  }
});

export async function assertWriting(h: Harness): Promise<void> {
  const paper = await coloured(h, PAPER);
  const width = Math.max(0, ...paper.map(([, , c]) => c));
  const ink = await coloured(h, INK);
  expect(ink.length).toBeGreaterThanOrEqual(8);
  expect(ink.every(([, , c]) => c * 100 < Math.max(width, 2) * 85)).toBe(true);
}

function hnoteJson(id: string, title: string | null, created: string, updated: string): { [k: string]: string | null | boolean } {
  return { id, title, previewUrl: null, isPinned: false, createdAt: created, updatedAt: updated };
}

function pageJson(id: string, position: number, preview: string | null): { [k: string]: string | number | null | string[] } {
  return { id, hnoteId: "hn-a", position, previewUrl: preview, drawingUrl: null, backgroundUrl: null, template: "blank", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" };
}

function seed(api: FakeApi): void {
  const remote = api.remote();
  remote.setHnotes([hnoteJson("hn-a", "Whiteboard", "2026-09-01T00:00:00Z", "2026-09-03T00:00:00Z"), hnoteJson("hn-b", null, "2026-09-01T00:00:00Z", "2026-09-04T00:00:00Z")]);
  remote.setPages("hn-a", [pageJson("p2", 1, null), pageJson("p1", 0, `{origin}${PREVIEW_PATH}?v=2026-09-03`)]);
  remote.setPages("hn-b", []);
  remote.setBlob(PREVIEW_PATH, "image/png", pagePng());
}

function start(): FakeApi {
  const api = FakeApi.start();
  apis.push(api);
  return api;
}

async function launch(api: FakeApi, notes: [string, string][]): Promise<Harness> {
  const h = Harness.withNotes(120, 40, notes);
  connect(h, { testApiUrl: api.url() });
  await net(h);
  return h;
}

function rows(h: Harness): string[] {
  const out: string[] = [];
  for (let row = 0; row < h.app.listLen(); row++) {
    const hn = hnoteAt(h.app, row);
    if (hn !== null) {
      out.push(hnoteLabel(hn));
    }
  }
  return out;
}

async function showHnotes(h: Harness): Promise<void> {
  backToList(h);
  if (h.app.list.mode !== "hnotes") {
    key(h, "tab");
  }
  await net(h);
  expect(h.app.list.mode).toBe("hnotes");
}

async function openHnote(h: Harness, label: string): Promise<void> {
  await showHnotes(h);
  key(h, "g");
  key(h, "g");
  for (let i = 0; i < rows(h).length; i++) {
    const hn = hnoteAt(h.app, h.app.list.selected);
    if (hn !== null && hnoteLabel(hn) === label) {
      break;
    }
    key(h, "j");
  }
  key(h, "enter");
  await net(h);
  const id = h.app.hnotes.listed().find((x) => hnoteLabel(x) === label)?.id ?? "";
  expect(top(h.app)).toEqual({ t: "hnote", id });
}

const calls = (api: FakeApi, method: string, path: string): ReturnType<FakeApi["apiCalls"]> => api.apiCalls().filter((c) => c.method === method && c.path() === path);

test("tab lists the hnotes newest first and enter opens their pages", async () => {
  const api = start();
  seed(api);
  const h = await launch(api, [["Linked note", "body"]]);
  key(h, "tab");
  await net(h);
  expect(rows(h)).toEqual(["untitled", "Whiteboard"]);
  const header = region(h, { ...h.app.layout().page, height: 1 });
  expect(header.includes("notes  [hnotes]") && header.includes("2 hnotes")).toBe(true);
  const list = explorerText(h);
  expect(list.includes("\uf040 Whiteboard") && list.includes("\uf040 untitled")).toBe(true);
  await openHnote(h, "Whiteboard");
  expect(h.app.focus).toBe(HNOTE);
  const titleRow = region(h, { ...h.app.layout().note, height: 1 });
  expect(titleRow.includes("\u2039 hnotes") && titleRow.includes("Whiteboard")).toBe(true);
  expect(titleRow).toContain("page 1 / 2");
  expect(titleRow).not.toContain("link");
  expect((await coloured(h, PAPER)).length).toBeGreaterThan(0);
  await assertWriting(h);
  key(h, "end");
  const s = screen(h);
  expect(s).toContain("page 2 \u2014 no preview yet");
  expect(cellOf(h, "page 1")[1]).toBeLessThan(cellOf(h, "page 2 \u2014 no preview yet")[1]);
  key(h, "home");
  key(h, "q");
  expect(top(h.app)).toEqual({ t: "list" });
  expect(h.app.focus).toBe(LIST);
  expect(h.app.list.mode).toBe("hnotes");
  expect(explorerText(h)).toContain("2 pages");
  await openHnote(h, "untitled");
  expect(screen(h)).toContain("no drawing yet");
  expect(screen(h)).toContain("open this note on your ipad to add a drawing.");
  const [x, y] = cellIn(h, h.app.layout().note, "\u2039 hnotes");
  click(h, x, y);
  expect(top(h.app)).toEqual({ t: "list" });
  key(h, "tab");
  const notes = explorerText(h);
  expect(notes.includes("Linked note") && !notes.includes("Whiteboard")).toBe(true);
  expect(calls(api, "POST", "/api/links")).toEqual([]);
});

test("an empty mirror says where handwritten notes come from", async () => {
  const h = await launch(start(), []);
  key(h, "tab");
  await net(h);
  expect(explorerText(h)).toContain(EMPTY_HNOTES);
});

test("slash filters the hnotes by title and hnotes are view only", async () => {
  const api = start();
  seed(api);
  const h = await launch(api, [["Text notebook", "body"]]);
  key(h, "tab");
  await net(h);
  key(h, "/");
  typeText(h, "white");
  expect(rows(h)).toEqual(["Whiteboard"]);
  key(h, "enter");
  expect(rows(h)).toEqual(["Whiteboard"]);
  expect(screen(h)).toContain("/white");
  key(h, "esc");
  expect(rows(h)).toEqual(["untitled", "Whiteboard"]);
  key(h, "d");
  key(h, "d");
  expect(screen(h)).toContain("hnotes are view only");
  expect(api.apiCalls().every((c) => c.method === "GET" || c.path().startsWith("/api/sync"))).toBe(true);
});

test("the preview refreshes while open and retries a failed image", async () => {
  const api = start();
  seed(api);
  const h = await launch(api, []);
  let left = 1;
  api.script((call) => {
    if (call.path() === PREVIEW_PATH && left === 1) {
      left = 0;
      return replyError(500, "INTERNAL", "boom");
    }
    return null;
  });
  await openHnote(h, "Whiteboard");
  const s = screen(h);
  expect(s).toContain("page 1 \u2014 preview could not load");
  expect(s).toContain("[ retry page 1 ]");
  const [x, y] = cellOf(h, "[ retry page 1 ]");
  click(h, x, y);
  await net(h);
  expect((await coloured(h, PAPER)).length).toBeGreaterThan(0);
  const previews = calls(api, "GET", PREVIEW_PATH);
  expect(previews.length).toBe(2);
  expect(previews[1]?.url ?? "").toContain("retry=1");
  const pages = (): number => calls(api, "GET", "/api/hnotes/hn-a/pages").length;
  const before = pages();
  event(h, { t: "focusGained" });
  await net(h);
  expect(pages()).toBe(before + 1);
  advance(h, 15_000);
  await net(h);
  expect(pages()).toBe(before + 2);
  key(h, "esc");
  advance(h, 60_000);
  await net(h);
  expect(pages()).toBe(before + 2);
  expect(h.app.hnotes.pane).toBeNull();
});

test("the keyboard walks the pages and the viewer stacks on top", async () => {
  const api = start();
  seed(api);
  const h = await launch(api, []);
  await openHnote(h, "Whiteboard");
  expect(h.app.focus).toBe(HNOTE);
  const scrolled = (): number => (h.app.hnotes.pane === null ? -1 : h.app.hnotes.pane.scroll);
  key(h, "pageDown");
  expect(scrolled()).toBeGreaterThan(0);
  key(h, "home");
  expect(scrolled()).toBe(0);
  key(h, "]");
  expect(scrolled()).toBeGreaterThan(0);
  key(h, "home");
  key(h, "enter");
  await net(h);
  expect(h.app.shell.stack).toEqual([{ t: "list" }, { t: "hnote", id: "hn-a" }, { t: "viewer" }]);
  expect(h.app.focus).toBe(ATTACH_VIEWER);
  await assertWriting(h);
  key(h, "esc");
  expect(h.app.focus).toBe(HNOTE);
  key(h, "p");
  expect(viewerOpen(h.app)).toBe(true);
  key(h, "esc");
  key(h, "o");
  await net(h);
  expect(h.files.opened.length).toBe(1);
  const opened = h.files.opened[0] ?? "";
  expect(opened.endsWith(".png")).toBe(true);
  expect(opened.startsWith(tmpdir())).toBe(true);
  expect([...readFileSync(opened)]).toEqual([...pagePng()]);
  key(h, "esc");
  expect(h.app.focus).toBe(LIST);
});

test("the graph shows handwritten notes and authored links in everything", async () => {
  const api = start();
  seed(api);
  const h = await launch(api, [["Linked note", "body"], ["Other", "[[Linked note]]"]]);
  const noteId = h.app.notes.find((n) => n.title === "Linked note")?.id ?? "";
  api.remote().addLink({ id: "l1", entityAType: "hnote", entityAId: "hn-a", entityBType: "note", entityBId: noteId, createdAt: "2026-09-05T00:00:00Z" });
  chord(h, "M", { shift: true });
  await net(h);
  expect(top(h.app)).toEqual({ t: "graph" });
  expect(calls(api, "GET", "/api/links").length).toBe(1);
  const nodes = graphNodes(h);
  expect(nodes.includes("Whiteboard") && nodes.includes("Linked note")).toBe(true);
  const [hn, nt] = ["hnote:hn-a", `note:${noteId}`];
  expect(h.app.graph.model.graph.links.some((l) => (l.source === hn && l.target === nt) || (l.source === nt && l.target === hn))).toBe(true);
  const [column, row] = graphCell(h, "Whiteboard");
  click(h, column, row);
  click(h, column, row);
  await net(h);
  expect(h.app.shell.stack).toEqual([{ t: "list" }, { t: "graph" }, { t: "hnote", id: "hn-a" }]);
  key(h, "q");
  expect(top(h.app)).toEqual({ t: "graph" });
});

test("the hnotes list is grouped by date like the desktop", async () => {
  const api = start();
  api.remote().setHnotes([hnoteJson("hn-1", "Fresh sketch", "2025-11-01T00:00:00Z", "2025-11-13T01:00:00Z"), hnoteJson("hn-2", "Last week sketch", "2025-11-01T00:00:00Z", "2025-11-04T10:00:00Z"), hnoteJson("hn-3", "Old sketch", "2024-03-01T00:00:00Z", "2024-03-02T00:00:00Z")]);
  const h = await launch(api, [["n", "x"]]);
  await showHnotes(h);
  key(h, "g");
  key(h, "g");
  const lines = screen(h).split("\n").map((l) => l.trim());
  const at = (needle: string): number => lines.findIndex((l) => l.startsWith(`\uf0d7 ${needle}`));
  expect(lines[at("today")]).toBe("\uf0d7 today  1 note");
  expect(lines[at("last week")]).toBe("\uf0d7 last week  1 note");
  expect(lines[at("2024")]).toBe("\uf0d7 2024  1 note");
  const row = (needle: string): number => lines.findIndex((l) => l.includes(needle));
  expect(at("today") < row("\uf040 Fresh sketch") && row("\uf040 Fresh sketch") < at("last week")).toBe(true);
  expect(at("last week") < row("\uf040 Last week sketch") && row("\uf040 Last week sketch") < at("2024")).toBe(true);
  expect(rows(h)[h.app.list.selected]).toBe("Fresh sketch");
  key(h, "j");
  expect(rows(h)[h.app.list.selected]).toBe("Last week sketch");
  key(h, "j");
  expect(rows(h)[h.app.list.selected]).toBe("Old sketch");
});
