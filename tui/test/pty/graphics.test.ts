import { expect, test } from "bun:test";
import { chmodSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { encodePng } from "../../src/core/image/png";
import { crop, raster, type Raster } from "../../src/core/image/raster";
import { PAGE, pdf, squareX } from "../../src/pages/fixture";
import { BlobDir, Store } from "../../src/store/repo";
import { FakeApi } from "../kit/fakeApi";
import type { Session } from "../kit/pty";
import { answering, keys, quit, start, tempDirs, type Answers } from "../kit/ptyMain";
import { meanDifference } from "../kit/sixel";
import { Screen } from "../kit/term";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const TITLE = "pictures";
const TOKEN = "pty-v6-token";
const PREVIEW = "/api/hnotes/hn-a/pages/p1/blobs/preview";
const COLS = 100;
const ROWS = 64;
const CELL: [number, number] = [10, 20];

type Terminal = { name: string; env: Record<string, string>; answers: Partial<Answers> | null; protocol: "kitty" | "iterm2" | "sixel" };
const TERMINALS: Terminal[] = [
  { name: "ghostty", env: { TERM: "xterm-ghostty", TERM_PROGRAM: "ghostty" }, answers: { kitty: true }, protocol: "kitty" },
  { name: "kitty", env: { TERM: "xterm-kitty", KITTY_WINDOW_ID: "1" }, answers: { kitty: true }, protocol: "kitty" },
  { name: "iterm2", env: { TERM_PROGRAM: "iTerm.app", LC_TERMINAL: "iTerm2" }, answers: { da: "\x1b[?62;4c" }, protocol: "iterm2" },
  { name: "wezterm", env: { TERM_PROGRAM: "WezTerm" }, answers: { da: "\x1b[?62;4c" }, protocol: "iterm2" },
  { name: "sixel", env: { TERM: "foot" }, answers: { da: "\x1b[?62;4;22c" }, protocol: "sixel" },
];

const fill = (w: number, h: number, colour: (x: number, y: number) => [number, number, number]): Raster => {
  const img = raster(w, h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const [r, g, b] = colour(x, y);
      img.data.set([r, g, b, 255], (y * w + x) * 4);
    }
  }
  return img;
};
const quarters = (): Raster =>
  fill(240, 120, (x, y) => ((x >= 118 && x < 122) || (y >= 58 && y < 62) ? [255, 255, 255] : x < 120 ? (y < 60 ? [220, 40, 40] : [40, 80, 220]) : y < 60 ? [40, 180, 80] : [230, 200, 40]));
const BANDS: [number, number, number][] = [[250, 245, 230], [200, 60, 120], [60, 140, 200], [30, 30, 40]];
const pagePreview = (): Raster => fill(300, 400, (_, y) => BANDS[Math.min(3, Math.floor(y / 100))] ?? [0, 0, 0]);

const setup = (data: TempData, api: FakeApi): void => {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the store opens");
  }
  const blobs = new BlobDir(join(data.path, "blobs"));
  const picture = opened.data.createFileFromBytes(blobs, "quarters.png", "image/png", encodePng(quarters(), 9));
  const pages = opened.data.createFileFromBytes(blobs, "pages.pdf", "application/pdf", pdf(3));
  if (!picture.ok || !pages.ok) {
    throw new Error("cached files");
  }
  const text = `intro\n\n![quarters.png](/api/files/${picture.data}/content)\n\n![\u{1f4c4} pages.pdf](/api/files/${pages.data}/content "open:/api/files/${pages.data}/content")\n\nend\n`;
  if (!opened.data.createNote({ title: TITLE, content: text }).ok) {
    throw new Error("a note");
  }
  opened.data.close();
  api.requireToken(TOKEN);
  const remote = api.remote();
  remote.setHnotes([{ id: "hn-a", title: "Whiteboard", previewUrl: null, isPinned: false, createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
  remote.setPages("hn-a", [{ id: "p1", hnoteId: "hn-a", position: 0, previewUrl: `{origin}${PREVIEW}?v=1`, drawingUrl: null, backgroundUrl: null, template: "blank", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
  remote.setBlob(PREVIEW, "image/png", encodePng(pagePreview(), 9));
};

const shown = (s: Session): Raster[] => {
  const screen = Screen.replay(COLS, ROWS, CELL, s.rawText());
  const rows = screen.pictureRows();
  const runs: [number, number][] = [];
  for (const r of rows) {
    const last = runs.at(-1);
    if (last !== undefined && last[1] === r) {
      last[1] = r + 1;
    } else {
      runs.push([r, r + 1]);
    }
  }
  return runs.flatMap(([from, to]) => {
    const p = screen.pictureInRows(from, to);
    return p === null ? [] : [p];
  });
};
const aspect = (img: Raster): number => img.width / Math.max(1, img.height);

const waitPicture = async (s: Session, what: string, wanted: (img: Raster) => boolean): Promise<Raster> => {
  const deadline = Date.now() + 20_000;
  for (;;) {
    const found = shown(s).filter(wanted).sort((a, b) => b.width * b.height - a.width * a.height)[0];
    if (found !== undefined) {
      return found;
    }
    if (Date.now() > deadline) {
      throw new Error(`timed out waiting for ${what}; pictures shown: ${JSON.stringify(shown(s).map((p) => [p.width, p.height]))}\n${s.screen()}`);
    }
    await Bun.sleep(50);
  }
};

const at = (img: Raster, x: number, y: number): [number, number, number] => {
  const px = Math.min(img.width - 1, Math.floor((x * img.width) / PAGE[0]));
  const py = Math.min(img.height - 1, Math.floor((y * img.height) / PAGE[1]));
  const i = (py * img.width + px) * 4;
  return [img.data[i] ?? 0, img.data[i + 1] ?? 0, img.data[i + 2] ?? 0];
};
const dark = (p: [number, number, number]): boolean => p[0] < 80 && p[1] < 80 && p[2] < 80;
const light = (p: [number, number, number]): boolean => p[0] > 200 && p[1] > 200 && p[2] > 200;
const assertPage = (img: Raster, n: number, what: string): void => {
  if (!dark(at(img, squareX(n) + 30, 70))) {
    throw new Error(`${what}: page ${n}'s square is not ink`);
  }
  for (const other of [1, 2, 3].filter((o) => squareX(o) !== squareX(n))) {
    if (!light(at(img, squareX(other) + 30, 70))) {
      throw new Error(`${what}: a square at page ${other}'s place`);
    }
  }
  const bar = at(img, 150, 365);
  if (!(bar[0] > 180 && bar[1] < 90 && bar[2] < 90)) {
    throw new Error(`${what}: the bar is not red: ${JSON.stringify(bar)}`);
  }
};

const run = async (t: Terminal): Promise<void> => {
  const api = FakeApi.start();
  try {
    const data = temp();
    setup(data, api);
    const s = start(data, COLS, ROWS, { ...t.env, RAVEN_TUI_IMAGES: "auto", RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: TOKEN });
    if (t.answers !== null) {
      s.respond(answering({ sizing: false, kitty: false, cell: CELL, size: [COLS, ROWS], ...t.answers }));
    }
    await s.waitForText(TITLE);
    await Bun.sleep(500);
    s.send(keys.ENTER);
    await s.waitForText("intro");
    const picture = await waitPicture(s, "the picture in the note", (img) => Math.abs(aspect(img) - 2) < 0.15);
    const off = meanDifference(picture, quarters());
    if (off >= 14) {
      throw new Error(`${t.name}: the picture in the note is ${off.toFixed(1)} off its source`);
    }
    s.send(keys.CTRL_END);
    s.send("\x1b[A\x1b[A");
    await s.waitForText("pages.pdf · page 1 of 3");
    const first = await waitPicture(s, "page 1 in the note", (img) => Math.abs(aspect(img) - 0.75) < 0.08);
    assertPage(first, 1, `${t.name}: the note's pdf embed`);
    s.send("k");
    await Bun.sleep(80);
    s.send("\x1bo");
    await s.waitForText("page 1 / 3");
    await Bun.sleep(80);
    s.send("0");
    await s.waitForText("page 1 / 3 · fit");
    const page = await waitPicture(s, "page 1 in the viewer", (img) => Math.abs(aspect(img) - 0.75) < 0.08 && img.height > first.height);
    assertPage(page, 1, `${t.name}: the viewer, page 1`);
    s.send("]");
    await s.waitForText("page 2 / 3 · fit");
    const second = await waitPicture(s, "page 2 in the viewer", (img) => Math.abs(aspect(img) - 0.75) < 0.08 && !dark(at(img, squareX(1) + 30, 70)));
    assertPage(second, 2, `${t.name}: the viewer, page 2`);
    s.send(keys.ESC);
    await Bun.sleep(80);
    s.send(keys.BACK);
    await Bun.sleep(80);
    await s.waitForText("[notes]");
    s.send("M");
    await s.waitFor("the graph", (x) => (x.split("\n")[0] ?? "").includes("graph"));
    await Bun.sleep(300);
    s.send("q");
    await s.waitForText("[notes]");
    s.send("\t");
    await s.waitForText("Whiteboard");
    s.send(keys.ENTER);
    await s.waitForText("page 1 / 1");
    const hnote = await waitPicture(s, "the hnote page", (img) => img.width > 600 && aspect(img) <= 0.84);
    const preview = pagePreview();
    const visible = Math.floor((preview.width * hnote.height) / hnote.width);
    const top = crop(preview, 0, 0, preview.width, Math.min(visible, preview.height));
    const offHnote = meanDifference(hnote, top);
    if (offHnote >= 14) {
      throw new Error(`${t.name}: the hnote page is ${offHnote.toFixed(1)} off its preview`);
    }
    const raw = s.rawText();
    const kittyImages = raw.includes("\x1b_Ga=t") || raw.includes("\x1b_Ga=T");
    const iterm = raw.includes("\x1b]1337;File=");
    const sixel = raw.includes("\x1bP0;1;0q");
    expect([kittyImages, iterm, sixel]).toEqual([t.protocol === "kitty", t.protocol === "iterm2", t.protocol === "sixel"]);
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    expect(api.apiCalls().some((c) => c.path() === PREVIEW)).toBe(true);
  } finally {
    api.stop();
  }
};

for (const t of TERMINALS) {
  test(`${t.name} gets ${t.protocol} for pictures, pdf pages and hnote pages`, () => run(t), 90_000);
}

test("Apple Terminal gets half blocks and Quick Look opens and closes from raven", async () => {
  const api = FakeApi.start();
  try {
    const data = temp();
    setup(data, api);
    const log = join(data.path, "opener.log");
    const script = join(data.path, "opener.sh");
    writeFileSync(script, `#!/bin/sh\necho "args: $*" >> '${log}'\ntrap 'echo terminated >> "${log}"; exit 0' TERM\ni=0\nwhile [ $i -lt 600 ]; do sleep 0.1; i=$((i+1)); done\n`);
    chmodSync(script, 0o755);
    const readLog = (): string => {
      try {
        return readFileSync(log, "utf8");
      } catch {
        return "";
      }
    };
    const waitLog = async (what: string, ready: (text: string) => boolean): Promise<string> => {
      const deadline = Date.now() + 10_000;
      while (!ready(readLog())) {
        if (Date.now() > deadline) {
          throw new Error(`timed out waiting for ${what}: ${readLog()}`);
        }
        await Bun.sleep(30);
      }
      return readLog();
    };
    const count = (text: string, needle: string): number => text.split(needle).length - 1;
    const s = start(data, COLS, ROWS, { TERM_PROGRAM: "Apple_Terminal", RAVEN_TUI_IMAGES: "auto", RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: TOKEN, RAVEN_TUI_OPENER: script });
    s.respond(answering({ sizing: false, kitty: false, cell: CELL, size: [COLS, ROWS], da: "\x1b[?1;2c" }));
    await s.waitForText(TITLE);
    await Bun.sleep(500);
    s.send(keys.ENTER);
    await s.waitForText("intro");
    await s.waitFor("half-blocks", (x) => x.includes("▀") || x.includes("▄"));
    const raw = s.rawText();
    expect(raw.includes("\x1b_Ga=t") || raw.includes("\x1b]1337;File=") || raw.includes("\x1bP0;1;0q")).toBe(false);
    s.send(keys.BACK);
    await Bun.sleep(80);
    await s.waitForText("[notes]");
    s.send("\t");
    await s.waitForText("Whiteboard");
    s.send(" ");
    expect(await waitLog("quick look", (x) => x.includes("args: -p "))).toContain(".png");
    s.send(" ");
    await waitLog("quick look closed", (x) => x.includes("terminated"));
    s.send(keys.ENTER);
    await s.waitForText("page 1 / 1");
    s.send(" ");
    await waitLog("a second quick look", (x) => count(x, "args: -p ") === 2);
    await s.waitForText("␣ close quick look");
    s.send("q");
    await waitLog("the second closed", (x) => count(x, "terminated") === 2);
    await s.waitForText("page 1 / 1");
    s.send(" ");
    await waitLog("a third quick look", (x) => count(x, "args: -p ") === 3);
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    await waitLog("closed at exit", (x) => count(x, "terminated") === 3);
  } finally {
    api.stop();
  }
}, 90_000);
