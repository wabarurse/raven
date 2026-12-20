import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { getHandwritten, handwrittenPages, INK_VIEW_ONLY, isInkNotebook, listHandwritten } from "../../src/net/handwritten";
import { hnoteImage, hnoteLabel } from "../../src/net/remote";
import { handle } from "../../src/runtime/remoteWorker";
import { BlobDir } from "../../src/store/repo";
import { Secret } from "../../src/store/settings";
import { FakeApi } from "../kit/fakeApi";
import { must } from "./device";

const apis: FakeApi[] = [];
const dirs: string[] = [];

afterEach(() => {
  for (const a of apis.splice(0)) {
    a.stop();
  }
  for (const d of dirs.splice(0)) {
    rmSync(d, { recursive: true, force: true });
  }
});

function start(): FakeApi {
  const a = FakeApi.start();
  apis.push(a);
  return a;
}

function client(api: FakeApi): ApiClient {
  return new ApiClient(new HttpClient("loopbackOnly"), api.url());
}

const hnote = (id: string, title: string, created: string) => ({ id, title, createdAt: created, updatedAt: created });
const notebook = (id: string, title: string, created: string, extra: Record<string, boolean | number | string | null> = {}) => ({
  id,
  title,
  bookmarked: false,
  pageCount: 3,
  coverTone: "dark",
  hasCover: false,
  manifestHash: "",
  pages: [],
  assets: [],
  createdAt: created,
  editedAt: created,
  revision: 1,
  deleted: false,
  ...extra,
});

test("a server without /api/inknotes lists the hnotes as before", async () => {
  const api = start();
  api.remote().addHnote(hnote("hn-a", "Whiteboard", "2026-09-01T00:00:00Z"));
  const c = client(api);
  const list = must(await listHandwritten(c));
  expect(list.map(hnoteLabel)).toEqual(["Whiteboard"]);
  expect(isInkNotebook(c, "hn-a")).toBe(false);
  expect(api.apiCalls().map((call) => call.path())).toContain("/api/inknotes/sync/snapshot");
});

test("ink notebooks come first, an hnote the importer already copied is shown once, the rest of the hnotes stay", async () => {
  const api = start();
  api.remote().addHnote(hnote("same", "Maths (old)", "2026-09-01T00:00:00Z"));
  api.remote().addHnote(hnote("only-old", "Old only", "2026-09-02T00:00:00Z"));
  api.remote().setInknotes([
    notebook("same", "Maths", "2026-09-01T00:00:00Z", { bookmarked: true, hasCover: true }),
    notebook("new", "New on the ipad", "2026-12-01T00:00:00Z"),
  ]);
  const c = client(api);
  const list = must(await listHandwritten(c));
  expect(list.map(hnoteLabel)).toEqual(["Maths", "New on the ipad", "Old only"]);
  expect(list[0]?.isPinned).toBe(true);
  expect(list[0]?.layout).toBe("pages");
  expect(isInkNotebook(c, "same")).toBe(true);
  expect(isInkNotebook(c, "only-old")).toBe(false);
  expect(list[0]?.previewUrl).toBe(`${api.url()}/api/inknotes/same/blobs/cover`);
  expect(list[1]?.previewUrl).toBeNull();
});

test("a notebook in folders is listed as its folder path and its title", async () => {
  const api = start();
  api.remote().setInkFolders([
    { id: "f1", parentId: null, name: "math117" },
    { id: "f2", parentId: "f1", name: "Problem Sets" },
  ]);
  api.remote().setInknotes([
    notebook("a", "Problem Set 8", "2026-12-01T00:00:00Z", { folderId: "f2" }),
    notebook("b", "Syllabus", "2026-12-02T00:00:00Z", { folderId: "f1" }),
    notebook("c", "Loose", "2026-12-03T00:00:00Z", { folderId: null }),
    notebook("d", "Orphan", "2026-12-04T00:00:00Z", { folderId: "gone" }),
  ]);
  const c = client(api);
  const list = must(await listHandwritten(c));
  expect(list.map(hnoteLabel).sort()).toEqual(["Loose", "Orphan", "math117 / Problem Sets / Problem Set 8", "math117 / Syllabus"]);
  expect(hnoteLabel(must(await getHandwritten(c, "a")))).toBe("math117 / Problem Sets / Problem Set 8");
});

test("a folder cycle in the data cannot hang the list", async () => {
  const api = start();
  api.remote().setInkFolders([
    { id: "x", parentId: "y", name: "x" },
    { id: "y", parentId: "x", name: "y" },
  ]);
  api.remote().setInknotes([notebook("a", "Deep", "2026-12-01T00:00:00Z", { folderId: "x" })]);
  const list = must(await listHandwritten(client(api)));
  expect(list.length).toBe(1);
});

test("an untitled notebook is untitled", async () => {
  const api = start();
  api.remote().setInknotes([notebook("n", "  ", "2026-12-01T00:00:00Z")]);
  const list = must(await listHandwritten(client(api)));
  expect(hnoteLabel(list[0] ?? hnote("x", "", ""))).toBe("untitled");
});

test("a notebook has one page, its cover", async () => {
  const api = start();
  api.remote().setInknotes([notebook("n", "Covered", "2026-12-01T00:00:00Z", { hasCover: true }), notebook("m", "Bare", "2026-12-02T00:00:00Z")]);
  api.remote().setBlob("/api/inknotes/n/blobs/cover", "image/png", new TextEncoder().encode("cover png"));
  const c = client(api);
  must(await listHandwritten(c));
  const pages = must(await handwrittenPages(c, "n"));
  expect(pages.length).toBe(1);
  const url = pages[0]?.previewUrl ?? "";
  expect(new TextDecoder().decode(must(await hnoteImage(c, url)))).toBe("cover png");
  expect(api.apiCalls().filter((call) => call.path().endsWith("/cover")).length).toBeGreaterThan(0);
  expect(must(await handwrittenPages(c, "m"))[0]?.previewUrl).toBeNull();
  expect(hnoteLabel(must(await getHandwritten(c, "n")))).toBe("Covered");
});

test("an hnote's pages still come from the hnotes routes", async () => {
  const api = start();
  api.remote().addHnote(hnote("hn-a", "Whiteboard", "2026-09-01T00:00:00Z"));
  api.remote().setPages("hn-a", [
    { id: "p1", hnoteId: "hn-a", position: 0, previewUrl: null, drawingUrl: null, backgroundUrl: null, template: "blank", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-01T00:00:00Z" },
  ]);
  api.remote().setInknotes([notebook("n", "Ink", "2026-12-01T00:00:00Z")]);
  const c = client(api);
  must(await listHandwritten(c));
  expect(must(await handwrittenPages(c, "hn-a")).map((p) => p.id)).toEqual(["p1"]);
});

test("an ink notebook is never bookmarked from the terminal; an hnote still is", async () => {
  const api = start();
  api.remote().addHnote(hnote("hn-a", "Whiteboard", "2026-09-01T00:00:00Z"));
  api.remote().setInknotes([notebook("n", "Ink", "2026-12-01T00:00:00Z")]);
  const c = client(api);
  const dir = mkdtempSync(join(tmpdir(), "tui-hw-"));
  dirs.push(dir);
  const blobs = new BlobDir(join(dir, "blobs"));
  await handle(c, blobs, { t: "hnotes" });
  const refused = await handle(c, blobs, { t: "bookmarkHnote", id: "n", on: true });
  expect(refused?.t === "bookmarked" && !refused.answer.ok && refused.answer.error.message).toBe(INK_VIEW_ONLY);
  expect(api.apiCalls().some((call) => call.method === "PATCH")).toBe(false);
  const done = await handle(c, blobs, { t: "bookmarkHnote", id: "hn-a", on: true });
  expect(done?.t === "bookmarked" && done.answer.ok).toBe(true);
  expect(api.apiCalls().some((call) => call.method === "PATCH")).toBe(true);
});
