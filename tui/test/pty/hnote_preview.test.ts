import { expect, test } from "bun:test";
import { chmodSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { FakeApi } from "../kit/fakeApi";
import { INK, writtenPagePng } from "../kit/pages";
import { cellOfScreen, keys, quit, start, tempDirs, until } from "../kit/ptyMain";

const temp = tempDirs();
const TOKEN = "pty-preview-token";
const PREVIEW = "/api/hnotes/hn-a/pages/p1/blobs/preview";

test("a written page shows its strokes, previews full screen and opens externally", async () => {
  const api = FakeApi.start();
  try {
    api.requireToken(TOKEN);
    const remote = api.remote();
    remote.setHnotes([{ id: "hn-a", title: "Whiteboard", previewUrl: null, isPinned: false, createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
    remote.setPages("hn-a", [{ id: "p1", hnoteId: "hn-a", position: 0, previewUrl: `{origin}${PREVIEW}?v=2026-09-03`, drawingUrl: null, backgroundUrl: null, template: "lined", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
    remote.setBlob(PREVIEW, "image/png", writtenPagePng(1224, 1584));
    const data = temp();
    const log = join(data.path, "viewer.log");
    const viewer = join(data.path, "viewer.sh");
    writeFileSync(viewer, `#!/bin/sh\necho "$1" >> '${log}'\n`);
    chmodSync(viewer, 0o755);
    const s = start(data, 120, 40, { RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: TOKEN, RAVEN_TUI_OPENER: viewer, TERM_PROGRAM: "Apple_Terminal" });
    await s.waitForText("no notes yet");
    s.send("\t");
    const screen = await s.waitForText("Whiteboard");
    const [column, row] = cellOfScreen(screen, "Whiteboard");
    s.send(keys.click(column, row));
    s.send(keys.click(column, row));
    await s.waitFor("the page", (t) => t.includes("page 1 / 1") && t.includes("▀"));
    await s.waitFor("the writing", () => s.colouredRows(INK) >= 8);
    const paneRows = s.colouredRows(INK);
    expect(s.screen()).toContain("⏎ view");
    s.send("p");
    await s.waitForText("+/- zoom");
    await s.waitFor("the preview's writing", () => s.colouredRows(INK) > Math.min(paneRows, 20));
    s.send(keys.ESC);
    await s.waitFor("back in the pane", (t) => t.includes("⏎ view"));
    s.send("o");
    let opened = "";
    await until("the viewer to be asked", () => {
      try {
        opened = readFileSync(log, "utf8").trim();
      } catch {
        opened = "";
      }
      return opened !== "";
    }, 10_000);
    expect(opened.endsWith(".png")).toBe(true);
    expect(Buffer.from(readFileSync(opened)).equals(Buffer.from(writtenPagePng(1224, 1584)))).toBe(true);
    s.send("q");
    await s.waitFor("the list", (t) => t.startsWith(" raven   notes  [hnotes]"));
    await quit(s);
    expect(await s.waitExit()).toBe(0);
  } finally {
    api.stop();
  }
}, 60_000);
