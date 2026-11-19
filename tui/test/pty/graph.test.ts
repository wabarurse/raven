import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Store } from "../../src/store/repo";
import { cli } from "../kit/bin";
import { FakeApi } from "../kit/fakeApi";
import { keys, quit, start, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const RIGHT = "\x1b[C";
const motion = (c: number, r: number): string => `\x1b[<35;${c + 1};${r + 1}M`;
const wheelUp = (c: number, r: number): string => `\x1b[<64;${c + 1};${r + 1}M`;
const drag = (from: [number, number], to: [number, number]): string => `\x1b[<0;${from[0] + 1};${from[1] + 1}M\x1b[<32;${to[0] + 1};${to[1] + 1}M\x1b[<0;${to[0] + 1};${to[1] + 1}m`;

const seed = (data: TempData): void => {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the database opens");
  }
  const store = opened.data;
  let now = 1_763_000_000_000;
  store.setClock(() => {
    now += 1000;
    return now;
  });
  const spokes = ["Ada", "Babbage", "Curie", "Darwin", "Euler", "Fermi"];
  const notes: [string, string][] = [["Hub", spokes.map((n) => `[[${n}]] `).join("")]];
  spokes.forEach((name, at) => {
    const extra = at === 0 ? " [[Babbage]] #people" : at === 2 ? " [[a note not written yet]]" : at === 4 ? " [[Fermi]] #people" : "";
    notes.push([name, `back to [[Hub]]${extra}`]);
  });
  for (const pair of ["Left", "Right"]) {
    notes.push([`${pair} one`, `[[${pair} two]]`], [`${pair} two`, `[[${pair} one]]`]);
  }
  for (const [title, content] of notes) {
    if (!store.createNote({ title, content }).ok) {
      throw new Error("a note");
    }
  }
  store.db.run("UPDATE notes SET is_public = 1 WHERE title = 'Hub'");
  store.close();
};

const lines = (screen: string): string[] => screen.split("\n");
const header = (screen: string): string => lines(screen)[0] ?? "";
const status = (screen: string): string => lines(screen).find((l) => l.startsWith(" VIEW")) ?? "";
const canvas = (screen: string): string => lines(screen).slice(2).join("\n");
const braille = (screen: string): number => [...screen].filter((c) => c >= "\u{2801}" && c <= "\u{28ff}").length;
const findCell = (screen: string, glyphs: string[], left: number, top: number, bottom: number): [number, number] | null => {
  const rows = lines(screen);
  for (let row = top; row < bottom && row < rows.length; row++) {
    const chars = [...(rows[row] ?? "")];
    const column = chars.findIndex((c, i) => i >= left && glyphs.includes(c));
    if (column !== -1) {
      return [column, row];
    }
  }
  return null;
};

test("the graph works in a real terminal", async () => {
  const api = FakeApi.start();
  try {
    const data = temp();
    seed(data);
    const stats = join(data.path, "stats.json");
    expect((await cli(data.path, ["settings", "set", "graph.tags", "true"], { RAVEN_USER_DATA_DIR: data.path })).code).toBe(0);
    const s = start(data, 120, 36, { RAVEN_TEST_API_URL: api.url(), RAVEN_TUI_STATS_FILE: stats });
    await s.waitFor("the notes", (t) => t.includes("Hub") && t.includes("11 notes"));
    s.send("M");
    let screen = await s.waitFor("the graph", (t) => header(t).includes("11 notes · 1 tag · 21 links"));
    expect(header(screen).startsWith(" ‹ notes  graph")).toBe(true);
    expect(status(screen).includes("hjkl pan") && status(screen).includes("q back")).toBe(true);
    let written = s.raw().length;
    for (;;) {
      await Bun.sleep(400);
      const now = s.raw().length;
      if (now === written) {
        break;
      }
      written = now;
    }
    screen = s.screen();
    expect(braille(screen)).toBeGreaterThan(40);
    expect(screen.includes("● Hub") || screen.includes("Hub ●")).toBe(true);
    const drawn = canvas(screen);
    for (const name of ["Ada", "Babbage", "Euler", "Fermi", "#people"]) {
      expect(drawn).toContain(name);
    }
    expect(drawn.includes("Left ") && drawn.includes("Right ")).toBe(true);
    expect(drawn).not.toContain("not written yet");
    await Bun.sleep(700);
    expect(s.raw().length).toBe(written);
    s.send("\t");
    screen = await s.waitFor("the focus", (t) => status(t).includes("◉ Hub · 12 links"));
    expect(canvas(screen)).toContain("◉");
    s.send("n");
    await s.waitFor("the next node", (t) => status(t).includes("◉ ") && !status(t).includes("◉ Hub"));
    s.send("N");
    await s.waitFor("the hub again", (t) => status(t).includes("◉ Hub · 12 links"));
    const before = canvas(s.screen());
    s.send("++");
    s.send(RIGHT);
    await s.waitFor("a closer view", (t) => canvas(t) !== before);
    await Bun.sleep(150);
    const closer = canvas(s.screen());
    expect(closer.includes("Left one") && closer.includes("Right one")).toBe(false);
    s.send("0");
    await s.waitFor("everything back in view", (t) => canvas(t).includes("Left ") && canvas(t).includes("Right ") && canvas(t).includes("Hub"));
    await Bun.sleep(1800);
    s.send(keys.ESC);
    await s.waitFor("no focus", (t) => !status(t).includes("◉"));
    const cell = findCell(s.screen(), ["●", "•", "◆", "♦"], 1, 2, 33);
    expect(cell).not.toBeNull();
    const [column, row] = cell ?? [0, 0];
    s.send(motion(column, row));
    await s.waitFor("a lit node", (t) => status(t).includes("◉"));
    s.send(wheelUp(column, row));
    s.send(wheelUp(column, row));
    await Bun.sleep(200);
    const shown = s.screen();
    s.send(drag([2, 3], [10, 6]));
    await s.waitFor("the view moved", (t) => t !== shown);
    s.send("0");
    await Bun.sleep(1800);
    s.send(motion(0, 0));
    s.send("/");
    s.send("tag:people");
    s.send(keys.ENTER);
    await s.waitFor("the filter", (t) => status(t).includes("/tag:people (3 match)"));
    s.send("/");
    await Bun.sleep(80);
    s.send(keys.ESC);
    await s.waitFor("the filter cleared", (t) => !status(t).includes("/tag:people"));
    await Bun.sleep(80);
    s.send("\t");
    await s.waitFor("the focus", (t) => status(t).includes("◉ Hub"));
    s.send(keys.ENTER);
    screen = await s.waitFor("the note's page", (t) => header(t).includes("‹ notes  ") && header(t).includes(" Hub"));
    expect(screen).toContain("Ada");
    s.send(keys.BACK);
    await s.waitFor("the graph again", (t) => header(t).startsWith(" ‹ notes  graph"));
    s.send("q");
    await s.waitFor("the list", (t) => t.startsWith(" raven   [notes]"));
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    const state = readFileSync(join(data.path, "state.json"), "utf8");
    expect(state.includes("twozero.graph.settings") || state.includes("twozero.saved-graphs")).toBe(false);
    const parsed: unknown = JSON.parse(readFileSync(stats, "utf8"));
    const frames = typeof parsed === "object" && parsed !== null && "frames" in parsed && typeof parsed.frames === "number" ? parsed.frames : -1;
    expect(frames >= 40 && frames < 1500).toBe(true);
  } finally {
    api.stop();
  }
}, 90_000);

test("graph in settings.toml decides what is drawn", async () => {
  const data = temp();
  seed(data);
  for (const [key, value] of [["graph.tags", "false"], ["graph.labels", "0"]] satisfies [string, string][]) {
    expect((await cli(data.path, ["settings", "set", key, value], { RAVEN_USER_DATA_DIR: data.path })).code).toBe(0);
  }
  const s = start(data, 110, 34);
  await s.waitForText("11 notes");
  s.send("M");
  await s.waitFor("the graph", (t) => header(t).includes("11 notes · 19 links"));
  await Bun.sleep(1500);
  const drawn = canvas(s.screen());
  expect(drawn.includes("#people") || drawn.includes("Hub")).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
