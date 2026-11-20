import { expect, test } from "bun:test";
import { readdirSync } from "node:fs";
import { join } from "node:path";
import type { Session } from "../kit/pty";
import { keys, notesIn, quit, start, startAndWrite, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const CTRL_Z = "\x1a";
const CTRL_Y = "\x19";
const CTRL_R = "\x12";
const nap = (ms: number): Promise<void> => Bun.sleep(ms);
const esc = async (s: Session): Promise<void> => {
  await nap(80);
  s.send(keys.ESC);
  await nap(80);
};

const waitDb = async (data: TempData, want: string): Promise<void> => {
  const deadline = Date.now() + 10_000;
  for (;;) {
    const notes = notesIn(data);
    if (notes.some((n) => n.title === "new note (1)" && n.content === want)) {
      return;
    }
    if (Date.now() > deadline) {
      throw new Error(`the store never held ${JSON.stringify(want)}: ${JSON.stringify(notes.map((n) => n.content))}`);
    }
    await nap(50);
  }
};

const firstRow = (screen: string): string => [...(screen.split("\n")[5] ?? "")].slice(6).join("").split(/\s+/u).filter((w) => w !== "").join(" ");
const waitFirstRow = (s: Session, want: string): Promise<string> => s.waitFor(`the note to read ${JSON.stringify(want)}`, (x) => firstRow(x) === want);

const openRow = async (s: Session, title: string): Promise<void> => {
  const screen = await s.waitForText(title);
  const rows: string[] = [];
  for (const line of screen.split("\n").slice(2)) {
    if (line.startsWith("─")) {
      break;
    }
    const words = line.split(/\s+/u).filter((w) => w !== "").reverse();
    const isHeader = (words[0] === "note" || words[0] === "notes") && /^\d+$/u.test(words[1] ?? "");
    if (!isHeader) {
      rows.push(line);
    }
  }
  const row = rows.findIndex((l) => l.includes(title));
  if (row === -1) {
    throw new Error(`${title} is not listed:\n${screen}`);
  }
  s.send(`gg${"j".repeat(row)}\r`);
};

test("Apple Terminal bytes undo and redo across autosave, pages and a relaunch", async () => {
  const data = temp();
  let s = await startAndWrite(data, "foo");
  expect(s.screen()).toContain("INSERT");
  await esc(s);
  await s.waitForText("NORMAL");
  s.send("u");
  await waitFirstRow(s, "");
  s.send(CTRL_R);
  await waitFirstRow(s, "foo");
  await waitDb(data, "foo");
  s.send("A bar");
  await waitFirstRow(s, "foo bar");
  s.send(CTRL_Z);
  await waitFirstRow(s, "foo");
  expect(s.screen()).toContain("INSERT");
  s.send(CTRL_Y);
  await waitFirstRow(s, "foo bar");
  await esc(s);
  s.send(CTRL_Z);
  await waitFirstRow(s, "foo");
  s.send(CTRL_R);
  await waitFirstRow(s, "foo bar");
  await waitDb(data, "foo bar");
  s.send("o2");
  await esc(s);
  await waitDb(data, "foo bar\n2");
  s.send("ggdd");
  await waitFirstRow(s, "2");
  s.send("p");
  s.send(".");
  await waitDb(data, "2\nfoo bar\nfoo bar");
  s.send("u");
  await waitDb(data, "2\nfoo bar");
  s.send("uu");
  await waitDb(data, "foo bar\n2");
  s.send("ggqaA;");
  await esc(s);
  s.send("jq@a");
  await waitDb(data, "foo bar;\n2;");
  s.send("u");
  await waitDb(data, "foo bar;\n2");
  s.send(keys.BACK);
  await s.waitForText("NORMAL  1/1");
  s.send(keys.NEW);
  await s.waitForText("new note (2)");
  s.send("second");
  await esc(s);
  s.send(keys.BACK);
  await s.waitForText("2 notes");
  await openRow(s, "new note (1)");
  await waitFirstRow(s, "foo bar;");
  s.send("u");
  await waitDb(data, "foo bar\n2");
  s.send(CTRL_R);
  await waitDb(data, "foo bar;\n2");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  expect(readdirSync(join(data.path, "undo")).length).toBeGreaterThan(0);
  s = start(data, 100, 30);
  await openRow(s, "new note (1)");
  await waitFirstRow(s, "foo bar;");
  s.send("u");
  await waitDb(data, "foo bar\n2");
  s.send("u");
  await waitDb(data, "foo bar");
  s.send(CTRL_R);
  await waitDb(data, "foo bar\n2");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 60_000);

test("kitty protocol bytes undo, redo and leave Insert mode", async () => {
  const data = temp();
  const s = start(data, 100, 30, { KITTY_WINDOW_ID: "1" });
  await s.waitForText("no notes yet");
  expect(s.rawText()).toContain("\x1b[?u");
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send("abc");
  await waitFirstRow(s, "abc");
  s.send("\x1b[27u");
  await s.waitForText("NORMAL");
  s.send("u");
  await waitFirstRow(s, "");
  for (const [bytes, want] of [["\x1b[114;5u", "abc"], ["\x1b[122;5u", ""], ["\x1b[122;6u", "abc"], ["\x1b[122;9u", ""], ["\x1b[122;10u", "abc"]] satisfies [string, string][]) {
    s.send(bytes);
    await waitFirstRow(s, want);
  }
  s.send("Ix");
  await waitFirstRow(s, "xabc");
  s.send("\x1b[122;5u");
  await waitFirstRow(s, "abc");
  s.send("\x1b[122;6u");
  await waitFirstRow(s, "xabc");
  s.send("\x1b[27u");
  await s.waitForText("NORMAL");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  await waitDb(data, "xabc");
}, 30_000);

test("the cursor shape follows the mode", async () => {
  const s = await startAndWrite(temp(), "shape");
  expect(s.rawText()).toContain("\x1b[6 q");
  await esc(s);
  await s.waitForText("NORMAL");
  s.send("gR");
  await s.waitForText("REPLACE");
  let raw = s.rawText();
  const bar = raw.lastIndexOf("\x1b[6 q");
  const block = raw.lastIndexOf("\x1b[2 q");
  const underline = raw.lastIndexOf("\x1b[4 q");
  expect(block > bar && underline > block).toBe(true);
  await esc(s);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  raw = s.rawText();
  expect(raw.lastIndexOf("\x1b[0 q")).toBeGreaterThan(raw.lastIndexOf("\x1b[2 q"));
}, 30_000);
