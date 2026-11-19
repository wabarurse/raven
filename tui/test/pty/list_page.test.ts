import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Session } from "../kit/pty";
import { keys, seedNotes, start, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const seed = (data: TempData): void => seedNotes(data, [["alpha", "first"], ["beta", "second"], ["gamma", "third"]]);
const nap = (): Promise<void> => Bun.sleep(80);
const header = (screen: string): string => screen.split("\n")[0] ?? "";

const roundTrip = async (s: Session, esc: string): Promise<void> => {
  s.send("\t");
  await s.waitFor("the hnotes", (x) => header(x).includes("notes  [hnotes]"));
  s.send("\t");
  await s.waitFor("the notes", (x) => header(x).includes("[notes]  hnotes"));
  s.send("j");
  await s.waitForText("NORMAL  2/3");
  s.send(keys.ENTER);
  const screen = await s.waitFor("the editor", (x) => header(x).includes("‹ notes  \u{f023} beta") && x.includes("NORMAL  ln 1, col 1"));
  expect(screen).toContain("second");
  s.send("i");
  await s.waitForText("INSERT  ln 1, col 1");
  await nap();
  s.send(esc);
  expect(header(await s.waitForText("NORMAL  ln 1, col 1"))).toContain("‹ notes  \u{f023} beta");
  s.send(keys.BACK);
  await s.waitFor("the list again", (x) => header(x).includes("[notes]  hnotes") && x.includes("NORMAL  2/3"));
  s.send("q");
  expect(await s.waitExit()).toBe(0);
};

test("Apple Terminal bytes open no search and make the round trip", async () => {
  const data = temp();
  seed(data);
  const s = start(data, 120, 40);
  const screen = await s.waitFor("the list drawn", (x) => x.includes("3 notes") && x.includes("  alpha") && x.includes("NORMAL  1/3"));
  expect(header(screen).startsWith(" raven   [notes]  hnotes")).toBe(true);
  expect(screen).toContain("▌ gamma");
  expect([...new TextEncoder().encode(keys.OPT_SPACE_NBSP)]).toEqual([0xc2, 0xa0]);
  for (const bytes of [keys.OPT_SPACE_META, keys.OPT_SPACE_NBSP]) {
    s.send(bytes);
    await Bun.sleep(200);
    const now = s.screen();
    expect(now.includes("┌ search") || now.includes("FIND")).toBe(false);
    expect(now).toContain("NORMAL  1/3");
  }
  s.send("/alp");
  await s.waitForText("1 of 3 notes");
  s.send(keys.ENTER);
  await nap();
  s.send(keys.ENTER);
  await s.waitFor("alpha in the editor", (x) => header(x).includes("‹ notes  \u{f023} alpha"));
  s.send(keys.BACK);
  await s.waitFor("the list", (x) => header(x).includes("[notes]  hnotes"));
  await nap();
  s.send(keys.ESC);
  await s.waitFor("the filter cleared", (x) => header(x).includes("3 notes") && !header(x).includes(" of 3 notes"));
  s.send("gg");
  await s.waitForText("NORMAL  1/3");
  await roundTrip(s, keys.ESC);
}, 30_000);

test("kitty protocol bytes open no search and make the round trip", async () => {
  const data = temp();
  seed(data);
  const s = start(data, 120, 40, { KITTY_WINDOW_ID: "1" });
  await s.waitForText("3 notes");
  expect(s.rawText()).toContain("\x1b[?u");
  s.send("\x1b[32;3u");
  await Bun.sleep(200);
  const screen = s.screen();
  expect(!screen.includes("┌ search") && screen.includes("NORMAL")).toBe(true);
  await roundTrip(s, "\x1b[27u");
}, 30_000);

test("folded groups survive a restart", async () => {
  const data = temp();
  seed(data);
  let s = start(data, 100, 30);
  await s.waitForText("NORMAL  1/3");
  s.send("zM");
  expect(await s.waitForText("\u{f0da} today  3 notes")).not.toContain("alpha");
  s.send("q");
  expect(await s.waitExit()).toBe(0);
  const state = readFileSync(join(data.path, "state.json"), "utf8");
  expect(state.includes("twozero.tui.listFolds") && state.includes("today")).toBe(true);
  s = start(data, 100, 30);
  expect(await s.waitForText("\u{f0da} today  3 notes")).not.toContain("alpha");
  s.send(keys.ENTER);
  await s.waitForText("\u{f0d7} today  3 notes");
  await s.waitForText("alpha");
  s.send("q");
  expect(await s.waitExit()).toBe(0);
}, 30_000);
