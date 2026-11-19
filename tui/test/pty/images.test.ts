import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Session } from "../kit/pty";
import { dataWithPicture, PICTURE_TITLE } from "../kit/pictureNote";
import { answering, keys, quit, start, tempDirs, until, type Answers } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const KITTY_ASKED = "\x1b_Gi=31337,s=1,v=1,a=q";
const SIZE_ASKED = "\x1b[14t";

const kept = (data: TempData, id: string): unknown => {
  const state: unknown = JSON.parse(readFileSync(join(data.path, "state.json"), "utf8"));
  const cache = typeof state === "object" && state !== null && "twozero.tui.graphics" in state ? state["twozero.tui.graphics"] : null;
  return typeof cache === "object" && cache !== null && id in cache ? Object.entries(cache).find(([k]) => k === id)?.[1] : null;
};

const waitRaw = (s: Session, what: string, needle: string): Promise<string> => s.waitFor(what, () => s.rawText().includes(needle), 20_000).then(() => s.rawText());

const show = async (data: TempData, env: Record<string, string>, a: Partial<Answers> | null, picture: string): Promise<[Session, string]> => {
  const s = start(data, 100, 30, { ...env, RAVEN_TUI_IMAGES: "auto" });
  if (a !== null) {
    s.respond(answering({ sizing: false, kitty: false, cell: [10, 20], size: [100, 30], ...a }));
  }
  await s.waitForText(PICTURE_TITLE);
  await Bun.sleep(700);
  s.send(keys.ENTER);
  await s.waitForText("before");
  return [s, await waitRaw(s, "the picture", picture)];
};

const done = async (s: Session): Promise<void> => {
  await quit(s);
  expect(await s.waitExit()).toBe(0);
};

test("kitty gets the kitty graphics protocol and the answer is kept", async () => {
  const data = temp();
  dataWithPicture(data);
  const [s, raw] = await show(data, { TERM: "xterm-kitty" }, { kitty: true }, "\x1b_Ga=t");
  expect(raw).toContain(KITTY_ASKED);
  const at = raw.indexOf("\x1b_Ga=t");
  expect(raw.slice(at, at + 60)).toContain("f=24");
  expect(raw).not.toContain("\x1b]1337;File=");
  expect(raw).not.toContain("\x1bP0;1;0q");
  await done(s);
  expect(kept(data, "xterm-kitty")).toEqual({ protocol: "kitty", cell: [10, 20], textSizing: false });
  const again = start(data, 100, 30, { TERM: "xterm-kitty", RAVEN_TUI_IMAGES: "auto" });
  await again.waitForText(PICTURE_TITLE);
  again.send(keys.ENTER);
  await again.waitForText("before");
  await waitRaw(again, "the picture from the kept answer", "\x1b_Ga=t");
  await done(again);
}, 60_000);

test("iTerm2 gets inline images", async () => {
  const data = temp();
  dataWithPicture(data);
  const [s, raw] = await show(data, { TERM_PROGRAM: "iTerm.app" }, { da: "\x1b[?62;4c" }, "\x1b]1337;File=inline=1");
  const at = raw.indexOf("\x1b]1337;File=inline=1");
  const head = raw.slice(at, at + 120);
  expect(head.includes("size=") && head.includes("width=") && head.includes("height=")).toBe(true);
  expect(raw.slice(raw.indexOf(":", at))).toContain("\x07");
  expect(raw).not.toContain("\x1b_Ga=t");
  await done(s);
  expect(kept(data, "iTerm.app/xterm-256color")).toEqual({ protocol: "iterm2", cell: [10, 20], textSizing: false });
}, 60_000);

test("a sixel terminal gets sixel", async () => {
  const data = temp();
  dataWithPicture(data);
  const [s] = await show(data, {}, { da: "\x1b[?62;4;22c" }, "\x1bP0;1;0q");
  const raw = await waitRaw(s, "the sixel colours", "#0;2;");
  const at = raw.indexOf("\x1bP0;1;0q");
  expect(raw.slice(at, at + 40)).toContain('"1;1;');
  expect(raw.slice(at)).toContain("\x1b\\");
  expect(raw).not.toContain("\x1b]1337;File=");
  expect(raw).not.toContain("\x1b_Ga=t");
  await done(s);
  expect(kept(data, "xterm-256color")).toEqual({ protocol: "sixel", cell: [10, 20], textSizing: false });
}, 60_000);

test("a silent terminal gets half blocks without waiting on it", async () => {
  const data = temp();
  dataWithPicture(data);
  const stats = join(data.path, "stats.json");
  const s = start(data, 100, 30, { RAVEN_TUI_IMAGES: "auto", RAVEN_TUI_STATS_FILE: stats });
  await s.waitForText(PICTURE_TITLE);
  s.send(keys.ENTER);
  await s.waitForText("before");
  const raw = await waitRaw(s, "the picture", "▄");
  expect(raw.split(SIZE_ASKED).length - 1).toBe(1);
  expect(raw.includes("38;2;") && raw.includes("48;2;")).toBe(true);
  for (const protocol of ["\x1b_Ga=t", "\x1b]1337;File=", "\x1bP0;1;0q"]) {
    expect(raw).not.toContain(protocol);
  }
  await until("the answer kept", () => {
    try {
      return kept(data, "xterm-256color") !== null;
    } catch {
      return false;
    }
  }, 5_000);
  await done(s);
  expect(kept(data, "xterm-256color")).toEqual({ protocol: "halfblocks", cell: [8, 16], textSizing: false });
  const timings: unknown = JSON.parse(readFileSync(stats, "utf8"));
  const first = typeof timings === "object" && timings !== null && "firstFrameMs" in timings ? timings.firstFrameMs : null;
  expect(typeof first).toBe("number");
}, 60_000);

test("images can be forced and switched off from the environment", async () => {
  const data = temp();
  dataWithPicture(data);
  let s = start(data, 100, 30, { RAVEN_TUI_IMAGES: "sixel" });
  await s.waitForText(PICTURE_TITLE);
  s.send(keys.ENTER);
  await s.waitForText("before");
  await waitRaw(s, "sixel data", "\x1bP0;1;0q");
  await done(s);
  s = start(data, 100, 30, { RAVEN_TUI_IMAGES: "off" });
  await s.waitForText(PICTURE_TITLE);
  s.send(keys.ENTER);
  const screen = await s.waitForText("picture.png · 64×32");
  expect(screen.includes("▀") || screen.includes("▄")).toBe(false);
  await done(s);
}, 60_000);
