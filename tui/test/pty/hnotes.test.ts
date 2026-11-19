import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { FakeApi } from "../kit/fakeApi";
import { writtenPagePng } from "../kit/pages";
import { ex, keys, quit, seedNotes, start, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const FOCUS_IN = "\x1b[I";
const TOKEN = "pty-p9-token";
const PREVIEW = "/api/hnotes/hn-a/pages/p1/blobs/preview";

const serve = (api: FakeApi): void => {
  api.requireToken(TOKEN);
  const remote = api.remote();
  const hnote = (id: string, title: string | null, updated: string): { [k: string]: string | null | boolean } => ({ id, title, previewUrl: null, isPinned: false, createdAt: "2026-09-01T00:00:00Z", updatedAt: updated });
  remote.setHnotes([hnote("hn-a", "Whiteboard", "2026-09-03T00:00:00Z"), hnote("hn-b", null, "2026-09-04T00:00:00Z")]);
  const page = (id: string, position: number, preview: string | null): { [k: string]: string | number | null | string[] } => ({ id, hnoteId: "hn-a", position, previewUrl: preview, drawingUrl: null, backgroundUrl: null, template: "blank", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" });
  remote.setPages("hn-a", [page("p2", 1, null), page("p1", 0, `{origin}${PREVIEW}?v=2026-09-03`)]);
  remote.setPages("hn-b", []);
  remote.setBlob(PREVIEW, "image/png", writtenPagePng(1224, 1584));
};

test("handwritten notes, links, connections and sharing work in a real terminal", async () => {
  const api = FakeApi.start();
  try {
    serve(api);
    const data = temp();
    seedNotes(data, [["Linked note", "body"]]);
    const opened = join(data.path, "opened.log");
    const s = start(data, 120, 36, { RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: TOKEN, RAVEN_TUI_OPEN_LOG: opened });
    await s.waitForText("Linked note");
    s.send("\t");
    const screen = await s.waitFor("the list", (t) => t.includes("\u{f040} Whiteboard") && t.includes("\u{f040} untitled"));
    expect(screen.startsWith(" raven   notes  [hnotes]")).toBe(true);
    s.send("j");
    s.send(keys.ENTER);
    expect(await s.waitFor("the page", (t) => t.includes("page 1 / 2") && t.includes("▀"))).not.toContain("link...");
    const pages = (): number => api.apiCalls().filter((c) => c.path() === "/api/hnotes/hn-a/pages").length;
    const before = pages();
    s.send(FOCUS_IN);
    await api.waitFor("a refresh", () => pages() > before);
    s.send("q");
    await s.waitFor("the hnotes", (t) => t.startsWith(" raven   notes  [hnotes]"));
    s.send("\t");
    await s.waitForText("Linked note");
    s.send(keys.ENTER);
    await s.waitForText("live preview");
    await ex(s, "share");
    await s.waitForText("p  make public");
    s.send("p");
    await s.waitForText("the note is public");
    s.send(keys.ESC);
    await ex(s, "open");
    const deadline = Date.now() + 10_000;
    let log = "";
    while (log.split("\n").filter((l) => l !== "").length < 1 && Date.now() < deadline) {
      try {
        log = readFileSync(opened, "utf8");
      } catch {
        log = "";
      }
      await Bun.sleep(50);
    }
    const lines = log.split("\n").filter((l) => l !== "");
    expect(lines.length).toBe(1);
    expect(lines[0]?.startsWith(`${api.url()}/share/note/`)).toBe(true);
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    const calls = api.apiCalls();
    expect(calls.some((c) => c.path() === PREVIEW)).toBe(true);
    expect(calls.some((c) => c.path() === "/api/links" && c.method === "POST")).toBe(false);
    expect(calls.every((c) => c.authorization === "Bearer pty-p9-token")).toBe(true);
  } finally {
    api.stop();
  }
}, 60_000);
