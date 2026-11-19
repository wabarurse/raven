import { expect, test } from "bun:test";
import { join } from "node:path";
import { encodePng } from "../../src/core/image/png";
import { crop, raster, resize, type Raster } from "../../src/core/image/raster";
import { pdf } from "../../src/pages/fixture";
import { BlobDir, Store } from "../../src/store/repo";
import type { Session } from "../kit/pty";
import { answering, keys, start, tempDirs, type Answers } from "../kit/ptyMain";
import { meanDifference } from "../kit/sixel";
import { Screen } from "../kit/term";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const COLS = 80;
const ROWS = 30;
const CELL: [number, number] = [10, 20];
const ABOVE = 20;
const WHEEL_DOWN = "\x1b[<65;20;10M";
const WHEEL_UP = "\x1b[<64;20;10M";

type Terminal = { name: string; env: Record<string, string>; answers: Partial<Answers> };
const TERMINALS: Terminal[] = [
  { name: "kitty", env: { TERM: "xterm-kitty", KITTY_WINDOW_ID: "1" }, answers: { kitty: true } },
  { name: "iterm2", env: { TERM_PROGRAM: "iTerm.app", LC_TERMINAL: "iTerm2" }, answers: { da: "\x1b[?62;4c" } },
  { name: "sixel", env: { TERM: "foot" }, answers: { da: "\x1b[?62;4;22c" } },
];

const quarters = (): Raster => {
  const img = raster(240, 120);
  for (let y = 0; y < 120; y++) {
    for (let x = 0; x < 240; x++) {
      const c = x < 120 ? (y < 60 ? [220, 40, 40] : [40, 80, 220]) : y < 60 ? [40, 180, 80] : [230, 200, 40];
      img.data.set([c[0] ?? 0, c[1] ?? 0, c[2] ?? 0, 255], (y * 240 + x) * 4);
    }
  }
  return img;
};

const setup = (data: TempData): number => {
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
  const text = [
    ...Array.from({ length: ABOVE }, (_, i) => `above ${i + 1}\n`),
    `![quarters.png](/api/files/${picture.data}/content)\n`,
    ...Array.from({ length: 80 }, (_, i) => `below ${i + 1}\n`),
    `![\u{1f4c4} pages.pdf](/api/files/${pages.data}/content "open:/api/files/${pages.data}/content")\n`,
  ].join("");
  if (!opened.data.createNote({ title: "pictures", content: text }).ok) {
    throw new Error("a note");
  }
  opened.data.close();
  return ABOVE + 81;
};

const masked = (s: Screen): string => s.text().replace(/\/api\/files\/[0-9a-f-]+/gu, "/api/files/<id>");
const shot = (s: Session): Screen => Screen.replay(COLS, ROWS, CELL, s.rawText());
const samePixels = (a: Raster, b: Raster): boolean => a.width === b.width && a.height === b.height && Buffer.from(a.data).equals(Buffer.from(b.data));
const rowOf = (s: Screen, needle: string): number => Array.from({ length: ROWS }, (_, r) => r).find((r) => s.rowText(r).includes(needle)) ?? -1;

const settle = async (s: Session): Promise<void> => {
  const deadline = Date.now() + 20_000;
  let len = s.raw().length;
  let quiet = Date.now();
  while (Date.now() - quiet < 150) {
    if (Date.now() > deadline) {
      throw new Error("the app never went quiet");
    }
    await Bun.sleep(20);
    const now = s.raw().length;
    if (now !== len) {
      len = now;
      quiet = Date.now();
    }
  }
};

const open = async (t: Terminal, data: TempData): Promise<Session> => {
  const s = start(data, COLS, ROWS, { ...t.env, RAVEN_TUI_IMAGES: "auto" });
  s.respond(answering({ sizing: false, kitty: false, cell: CELL, size: [COLS, ROWS], ...t.answers }));
  await s.waitForText("pictures");
  await settle(s);
  await Bun.sleep(400);
  s.send(keys.ENTER);
  await s.waitForText("above 1");
  await settle(s);
  await settle(s);
  return s;
};

const assertPictureInPlace = (name: string, step: number, s: Screen): void => {
  const rows = s.pictureRows();
  expect(s.overflowed).toBe(false);
  const first = rows[0];
  const last = rows.at(-1);
  if (first === undefined || last === undefined) {
    return;
  }
  expect(rows.length).toBe(last - first + 1);
  expect(first >= 2 && last < ROWS - 3).toBe(true);
  const got = s.pictureInRows(first, last + 1);
  expect(got).not.toBeNull();
  if (got === null) {
    return;
  }
  const full = resize(quarters(), got.width, Math.floor(got.width / 2));
  const want = crop(full, 0, 0, got.width, Math.min(got.height, full.height));
  const off = meanDifference(got, want);
  if (off >= 6) {
    throw new Error(`${name} step ${step}: the picture is ${off.toFixed(1)} off its source`);
  }
};

const done = async (s: Session): Promise<void> => {
  s.send(":qa\r");
  expect(await s.waitExit()).toBe(0);
};

for (const t of TERMINALS) {
  test(`the wheel scrolls past a picture as ctrl-e does in ${t.name}`, async () => {
    const dataWheel = temp();
    setup(dataWheel);
    const dataKeys = temp();
    setup(dataKeys);
    const wheel = await open(t, dataWheel);
    const byKeysRun = await open(t, dataKeys);
    let sawWhole = false;
    let sawCut = false;
    let sawGoneAfter = false;
    for (let step = 0; step < 24; step++) {
      const down = step < 12;
      wheel.send(down ? WHEEL_DOWN : WHEEL_UP);
      byKeysRun.send(down ? "3\x05" : "3\x19");
      await settle(wheel);
      await settle(byKeysRun);
      const a = shot(wheel);
      const b = shot(byKeysRun);
      expect(masked(a)).toBe(masked(b));
      if (!samePixels(a.pixels(), b.pixels())) {
        throw new Error(`${t.name} step ${step}: the wheel's pixels are not the keys' (${JSON.stringify(a.pictureRows())} vs ${JSON.stringify(b.pictureRows())})`);
      }
      assertPictureInPlace(t.name, step, a);
      const rows = a.pictureRows().length;
      sawWhole = sawWhole || rows >= 10;
      sawCut = sawCut || (rows >= 1 && rows < 10 && rowOf(a, "below 1") === -1);
      sawGoneAfter = sawGoneAfter || (rows === 0 && rowOf(a, "above") === -1);
    }
    expect(sawCut).toBe(true);
    expect(sawWhole).toBe(true);
    expect(sawGoneAfter).toBe(true);
    expect(rowOf(shot(wheel), "above 1")).not.toBe(-1);
    await done(wheel);
    await done(byKeysRun);
  }, 120_000);
}

const viewer = async (t: Terminal): Promise<Raster[]> => {
  const dataWheel = temp();
  const pdfLine = setup(dataWheel);
  const dataKeys = temp();
  setup(dataKeys);
  const wheel = await open(t, dataWheel);
  const byKeysRun = await open(t, dataKeys);
  for (const s of [wheel, byKeysRun]) {
    s.send(`${pdfLine + 1}G`);
    await settle(s);
    s.send("\x1bo");
    await s.waitForText("page 1 / 3");
    await settle(s);
  }
  const shots: Raster[] = [];
  for (let step = 0; step < 8; step++) {
    const down = step < 4;
    wheel.send(down ? WHEEL_DOWN : WHEEL_UP);
    await settle(wheel);
    wheel.send(down ? WHEEL_DOWN : WHEEL_UP);
    byKeysRun.send(down ? "jjj" : "kkk");
    await settle(wheel);
    await settle(byKeysRun);
    const a = shot(wheel);
    const b = shot(byKeysRun);
    expect(a.text()).toBe(b.text());
    if (!samePixels(a.pixels(), b.pixels())) {
      throw new Error(`${t.name} viewer step ${step}: the wheel's pixels are not the keys'`);
    }
    const rows = a.pictureRows();
    expect(a.overflowed).toBe(false);
    expect(rows[0]).toBe(2);
    expect((rows.at(-1) ?? ROWS) <= ROWS - 4).toBe(true);
    const page = a.pictureInRows(2, ROWS - 3);
    expect(page).not.toBeNull();
    if (page !== null) {
      shots.push(page);
    }
  }
  for (const s of [wheel, byKeysRun]) {
    s.send("\x1b");
    await settle(s);
    await done(s);
  }
  return shots;
};

test("the wheel scrolls a tall pdf page in the viewer as j does and every protocol shows the same", async () => {
  const shots: [string, Raster[]][] = [];
  for (const t of TERMINALS) {
    shots.push([t.name, await viewer(t)]);
  }
  const kitty = shots[0]?.[1] ?? [];
  for (const [name, other] of shots.slice(1)) {
    kitty.forEach((a, step) => {
      const b = other[step];
      const off = b === undefined ? Number.MAX_VALUE : meanDifference(b, a);
      if (off >= (name === "sixel" ? 12 : 0.5)) {
        throw new Error(`${name} viewer step ${step}: ${off.toFixed(1)} off what kitty shows`);
      }
    });
  }
}, 240_000);
