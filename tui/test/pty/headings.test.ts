import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Session } from "../kit/pty";
import { answering, keys, seedNotes, start, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const NOTE = "# Title\n## Sub\n### Small\nbody line\n";
const ENV = { TERM: "xterm-kitty", KITTY_WINDOW_ID: "1", RAVEN_TUI_IMAGES: "auto" };
const settle = (): Promise<void> => Bun.sleep(250);
const count = (hay: string, needle: string): number => hay.split(needle).length - 1;

const seed = (): TempData => {
  const data = temp();
  seedNotes(data, [["sizes", NOTE]]);
  return data;
};

const startAnswering = async (data: TempData, sizing: boolean): Promise<Session> => {
  const s = start(data, 100, 30, ENV);
  s.respond(answering({ sizing, kitty: true, cell: [10, 20], size: [100, 30] }));
  await s.waitForText("sizes");
  const state = join(data.path, "state.json");
  const deadline = Date.now() + 20_000;
  for (;;) {
    let text = "";
    try {
      text = readFileSync(state, "utf8");
    } catch {
      text = "";
    }
    if (text.includes("textSizing")) {
      break;
    }
    if (Date.now() > deadline) {
      throw new Error("the answers were never remembered");
    }
    await Bun.sleep(20);
  }
  await Bun.sleep(100);
  return s;
};

const openNote = async (s: Session): Promise<void> => {
  s.send(keys.ENTER);
  await s.waitForText("body line");
};

test("a terminal that sizes text gets sized headings and the cursor follows them", async () => {
  const data = seed();
  const s = await startAnswering(data, true);
  const mark = s.rawText().length;
  await openNote(s);
  await settle();
  let raw = s.rawText().slice(mark);
  for (const c of ["#", "T", "i", "t", "l", "e"]) {
    expect(raw).toContain(`\x1b]66;s=3;${c}\x07`);
  }
  for (const c of ["S", "u", "b"]) {
    expect(raw).toContain(`\x1b]66;s=2;${c}\x07`);
  }
  expect(raw).not.toContain("66;s=2;m");
  expect(raw).not.toContain("66;s=1;");
  const lines = s.screen().split("\n");
  const body = lines.findIndex((l) => l.includes("body line"));
  const small = lines.findIndex((l) => l.includes("Small"));
  expect(body).toBe(small + 1);
  const x = (lines[body] ?? "").indexOf("body");
  const top = small - 6;
  s.send("gg0");
  await settle();
  expect(s.cursor()).toEqual([top, x]);
  s.send("w");
  await settle();
  expect(s.cursor()).toEqual([top, x + 6]);
  s.send("l");
  await settle();
  expect(s.cursor()).toEqual([top, x + 9]);
  s.send("j0w");
  await settle();
  expect(s.cursor()).toEqual([top + 4, x + 6]);
  const mark2 = s.rawText().length;
  s.send("iZ");
  await settle();
  expect(s.rawText().slice(mark2)).toContain("\x1b]66;s=2;Z\x07");
  expect(s.cursor()).toEqual([top + 4, x + 8]);
  s.send(keys.ESC);
  await settle();
  s.send("u");
  await settle();
  expect(readFileSync(join(data.path, "state.json"), "utf8")).toContain('"textSizing": true');
  s.send(":qa\r");
  expect(await s.waitExit()).toBe(0);
  const again = start(data, 100, 30, ENV);
  await again.waitForText("sizes");
  again.send(keys.ENTER);
  await again.waitForText("body line");
  await settle();
  raw = again.rawText();
  expect(raw).toContain("\x1b]66;s=3;T\x07");
  again.send(":qa\r");
  expect(await again.waitExit()).toBe(0);
}, 60_000);

test("a terminal that does not size text gets no multicells", async () => {
  const data = seed();
  const s = await startAnswering(data, false);
  const mark = s.rawText().length;
  await openNote(s);
  await settle();
  expect(count(s.rawText().slice(mark), "\x1b]66;")).toBe(0);
  const lines = s.screen().split("\n");
  const title = lines.findIndex((l) => l.includes("Title"));
  const body = lines.findIndex((l) => l.includes("body line"));
  expect(body).toBe(title + 4);
  s.send(":qa\r");
  expect(await s.waitExit()).toBe(0);
}, 60_000);
