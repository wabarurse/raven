import { expect, test } from "bun:test";
import type { Session } from "../kit/pty";
import { keys, quit, seedNotes, start, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const COLS = 60;
const PLAIN = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee";
const PARAGRAPH = `${PLAIN} **bold words here** then a [[target note]] and [[a much longer target note name|alias]] and 日本語の文章も入る and some more plain words to wrap end`;

const lineCol = (screen: string): [number, number] => {
  const m = / ln (\d+), col (\d+)/u.exec(screen);
  if (m === null) {
    throw new Error(`no ln on the status row:\n${screen}`);
  }
  return [Number(m[1]), Number(m[2])];
};

const paragraphRows = (screen: string): [number, number] => {
  const lines = screen.split("\n");
  const intro = lines.findIndex((l) => l.trim() === "intro");
  const short = lines.findIndex((l) => l.trim() === "short");
  return [intro + 1, short - intro - 1];
};

type Where = { line: number; y: number; x: number };
const where = (s: Session): Where => {
  const [line] = lineCol(s.screen());
  const [y, x] = s.cursor();
  return { line, y, x };
};

const step = async (s: Session, key: string): Promise<Where> => {
  const before = JSON.stringify(where(s));
  s.send(key);
  for (let i = 0; i < 100; i++) {
    await Bun.sleep(20);
    if (JSON.stringify(where(s)) !== before) {
      break;
    }
  }
  await Bun.sleep(40);
  return where(s);
};

test("j and k step one screen row through a wrapped paragraph", async () => {
  const data = temp();
  seedNotes(data, [["para", `intro\n${PARAGRAPH}\nshort\nafter`]]);
  const s = start(data, COLS, 30);
  await s.waitForText("1 note");
  s.send(keys.ENTER);
  await s.waitForText("NORMAL  ln 1, col 1");
  expect(paragraphRows(s.screen())[1]).toBeGreaterThanOrEqual(4);
  let w = await step(s, "j");
  const [firstRow, rows] = paragraphRows(s.screen());
  expect([w.line, w.y]).toEqual([2, firstRow]);
  for (let row = 1; row < rows; row++) {
    w = await step(s, "j");
    expect([w.line, w.y]).toEqual([2, firstRow + row]);
  }
  expect((await step(s, "j")).line).toBe(3);
  for (let row = rows - 1; row >= 0; row--) {
    w = await step(s, "k");
    expect([w.line, w.y]).toEqual([2, firstRow + row]);
  }
  expect((await step(s, "\x1b[B")).y).toBe(firstRow + 1);
  expect((await step(s, "\x1b[A")).y).toBe(firstRow);
  s.send("0");
  await s.waitForText("ln 2, col 1 ");
  const x0 = (await step(s, "30l")).x;
  for (let row = 1; row < rows - 1; row++) {
    w = await step(s, "j");
    expect(w.y).toBe(firstRow + row);
    expect(Math.abs(w.x - x0)).toBeLessThanOrEqual(1);
  }
  await step(s, "j");
  expect((await step(s, "j")).line).toBe(3);
  await step(s, "k");
  w = await step(s, "k");
  expect(w.y).toBe(firstRow + rows - 2);
  expect(Math.abs(w.x - x0)).toBeLessThanOrEqual(1);
  s.send("gg");
  await s.waitForText("ln 1, col 1 ");
  expect((await step(s, "3j")).line).toBe(4);
  s.send("gg");
  await s.waitForText("ln 1, col 1 ");
  await step(s, "gj");
  w = await step(s, "gj");
  expect([w.line, w.y]).toEqual([2, firstRow + 1]);
  w = await step(s, "gk");
  expect([w.line, w.y]).toEqual([2, firstRow]);
  s.send("i");
  await s.waitForText("INSERT");
  w = await step(s, "\x1b[B");
  expect([w.line, w.y]).toEqual([2, firstRow + 1]);
  w = await step(s, "\x1b[B");
  expect([w.line, w.y]).toEqual([2, firstRow + 2]);
  w = await step(s, "\x1b[A");
  expect([w.line, w.y]).toEqual([2, firstRow + 1]);
  expect(s.screen()).toContain("INSERT");
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("gg");
  await s.waitForText("ln 1, col 1 ");
  await step(s, "j");
  s.send("v");
  await s.waitForText("VISUAL");
  w = await step(s, "j");
  expect([w.line, w.y]).toEqual([2, firstRow + 1]);
  w = await step(s, "gk");
  expect([w.line, w.y]).toEqual([2, firstRow]);
  expect(s.screen()).toContain("VISUAL");
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("0");
  await s.waitForText("ln 2, col 1 ");
  await Bun.sleep(60);
  const xStart = s.cursor()[1];
  let y = firstRow;
  for (let i = 0; i < 12; i++) {
    w = await step(s, "w");
    expect(w.line).toBe(2);
    if (w.y !== y) {
      expect([w.y, w.x]).toEqual([firstRow + 1, xStart]);
      y = w.y;
      break;
    }
  }
  expect(y).toBe(firstRow + 1);
  s.send("gg");
  await s.waitForText("ln 1, col 1 ");
  s.send("dj");
  await s.waitFor("dj", (x) => !x.includes("alpha bravo") && x.includes("short"));
  expect(s.screen().split("\n").some((l) => l.trim() === "intro")).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 60_000);
