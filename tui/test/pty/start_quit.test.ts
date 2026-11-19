import { afterEach, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { APP_NAME } from "../../src/store/paths";
import { runBinary } from "../kit/bin";
import { closeAll, RESTORED } from "../kit/pty";
import { back, ex, keys, quit, start } from "../kit/ptyMain";
import { TempData } from "../kit/tempData";

const temps: TempData[] = [];
const temp = (): TempData => {
  const t = new TempData();
  temps.push(t);
  return t;
};
afterEach(() => {
  closeAll();
  for (const t of temps.splice(0)) {
    t.remove();
  }
});

const has = (raw: string, needle: string): boolean => raw.includes(needle);

test("the binary is named after the app", () => {
  const pkg: unknown = JSON.parse(readFileSync(join(import.meta.dir, "..", "..", "package.json"), "utf8"));
  const bin = typeof pkg === "object" && pkg !== null && "bin" in pkg ? pkg.bin : null;
  expect(bin !== null && typeof bin === "object" ? Object.keys(bin) : []).toEqual([APP_NAME]);
});

test("it takes the terminal over and gives it back", async () => {
  const data = temp();
  const s = start(data, 120, 40);
  const screen = await s.waitForText("no notes yet");
  expect(screen.startsWith(" raven   [notes]  hnotes") && screen.includes("NORMAL")).toBe(true);
  expect(s.modes()).toEqual({ alternateScreen: true, mouseCapture: true, bracketedPaste: true, cursorHidden: true });
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  expect(s.modes()).toEqual(RESTORED);
  expect(s.screen().trim()).toBe("");
}, 20_000);

test("nothing is written while idle", async () => {
  const data = temp();
  const s = start(data, 120, 40);
  await s.waitForText("no notes yet");
  await Bun.sleep(200);
  const written = s.raw().length;
  await Bun.sleep(1200);
  expect(s.raw().length).toBe(written);
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 20_000);

test("it refuses to start without a terminal", async () => {
  const data = temp();
  for (const headless of [false, true]) {
    const out = await runBinary([], headless ? { RAVEN_USER_DATA_DIR: data.path, RAVEN_HEADLESS: "1" } : { RAVEN_USER_DATA_DIR: data.path });
    expect(out.code).toBe(2);
    expect(out.stdout).toBe("");
    expect(out.stderr.startsWith(APP_NAME)).toBe(true);
  }
  expect(existsSync(data.dbPath())).toBe(false);
}, 20_000);

test("a second app on the same data dir starts too", async () => {
  const data = temp();
  const first = start(data, 100, 30);
  await first.waitForText("no notes yet");
  const second = start(data, 100, 30);
  const said = await second.waitForText("no notes yet");
  expect(said).not.toContain("already running");
  await quit(second);
  expect(await second.waitExit()).toBe(0);
  expect(second.modes()).toEqual(RESTORED);
  await quit(first);
  expect(await first.waitExit()).toBe(0);
}, 20_000);

test("the terminal title follows the active note and is given back", async () => {
  const data = temp();
  const s = start(data, 100, 30);
  await s.waitForText("no notes yet");
  await s.waitFor("the app's title", () => has(s.rawText(), "\x1b]2;raven\x07"));
  expect(has(s.rawText(), "\x1b[22;0t")).toBe(true);
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  await s.waitFor("the note's title", () => has(s.rawText(), "\x1b]2;raven \u{b7} new note (1)\x07"));
  let mark = s.rawText().length;
  await ex(s, "rename plan b");
  await s.waitFor("the renamed title", () => has(s.rawText().slice(mark), "\x1b]2;raven \u{b7} plan b\x07"));
  mark = s.rawText().length;
  await back(s);
  await s.waitFor("the list's title", () => has(s.rawText().slice(mark), "\x1b]2;raven\x07"));
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  const raw = s.rawText();
  expect(raw.lastIndexOf("\x1b[23;0t")).toBeGreaterThan(raw.lastIndexOf("\x1b]2;"));
}, 20_000);
