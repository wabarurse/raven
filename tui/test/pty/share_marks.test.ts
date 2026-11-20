import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { isoFromMillis } from "../../src/core/time";
import { Store } from "../../src/store/repo";
import { cli } from "../kit/bin";
import type { Session } from "../kit/pty";
import { keys, start, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const LOCK = "\u{f023}";
const GLOBE = "\u{f0ac}";
const COUNT = 60;
const title = (n: number): string => `note ${String(n).padStart(2, "0")} of the owner`;
const isPublic = (n: number): boolean => n % 7 === 3;

const seed = (data: TempData): void => {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the store opens");
  }
  const store = opened.data;
  const now = Math.floor(Date.now() / 1000);
  for (let n = 1; n <= COUNT; n++) {
    const made = store.createNote({ title: title(n), content: `# ${title(n)}\n\nsome text #tag${n % 4}` });
    if (!made.ok) {
      throw new Error("a note");
    }
    const stamp = isoFromMillis((now - n * 2 * 86_400) * 1000);
    store.db.run("UPDATE notes SET updated_at = ?1, created_at = ?1, is_public = ?2, dirty = 0 WHERE id = ?3", [stamp, isPublic(n) ? 1 : 0, made.data.id]);
  }
  store.close();
};

const check = (screen: string): number => {
  expect(screen.includes("\u{1f512}") || screen.includes("\u{1f310}")).toBe(false);
  expect(screen.includes(LOCK) || screen.includes(GLOBE)).toBe(false);
  let rows = 0;
  for (const line of screen.split("\n").slice(2)) {
    const chars = [...line];
    const text = chars.slice(2).join("");
    if (!text.startsWith("note ") || !text.includes("of the owner")) {
      continue;
    }
    expect((chars[0] === "▌" || chars[0] === " ") && chars[1] === " ").toBe(true);
    rows += 1;
  }
  return rows;
};

const waitRows = async (s: Session, what: string, atLeast: number): Promise<void> => {
  await s.waitFor(what, (x) => x.includes("NORMAL  ") && x.split("\n").slice(2).filter((l) => l.includes("of the owner")).length >= atLeast);
  await Bun.sleep(150);
  expect(check(s.screen())).toBeGreaterThanOrEqual(atLeast);
};

const headerShows = async (s: Session, n: number, mark: string): Promise<void> => {
  s.send(keys.ENTER);
  const want = `‹ notes  ${mark} ${title(n)}`;
  await s.waitFor(want, (x) => (x.split("\n")[0] ?? "").includes(want));
  await Bun.sleep(100);
  s.send(keys.ESC);
  await Bun.sleep(80);
  s.send(keys.BACK);
  await s.waitFor("the list again", (x) => x.startsWith(" raven"));
};

test("share marks show in the editor header only and ascii is a setting", async () => {
  const data = temp();
  seed(data);
  let s = start(data, 120, 40);
  await s.waitForText(`${COUNT} notes`);
  await waitRows(s, "the list", 25);
  s.send("5j");
  await waitRows(s, "a row further down selected", 25);
  for (let i = 0; i < 3; i++) {
    s.send("\x1b[<65;20;10M");
  }
  await waitRows(s, "the wheel", 25);
  s.send("G");
  await s.waitForText(`NORMAL  ${COUNT}/${COUNT}`);
  await waitRows(s, "the end of the list", 25);
  await headerShows(s, COUNT, LOCK);
  await waitRows(s, "back from the note", 25);
  s.send("gg2j");
  await s.waitForText("NORMAL  3/");
  await headerShows(s, 3, GLOBE);
  s.resize(80, 24);
  s.send("gg");
  await waitRows(s, "80 columns", 10);
  s.send("q");
  expect(await s.waitExit()).toBe(0);
  const out = await cli(data.path, ["settings", "set", "icons", "ascii"], { RAVEN_USER_DATA_DIR: data.path });
  expect(out.code).toBe(0);
  expect(readFileSync(join(data.path, "settings.toml"), "utf8")).toContain('icons = "ascii"');
  s = start(data, 120, 40);
  await s.waitForText(`${COUNT} notes`);
  await waitRows(s, "the list in ascii", 25);
  expect([...s.screen()].some((c) => (c.codePointAt(0) ?? 0) >= 0xe000 && (c.codePointAt(0) ?? 0) <= 0xf8ff)).toBe(false);
  s.send("2j");
  await s.waitForText("NORMAL  3/");
  await headerShows(s, 3, "@");
  s.send("G");
  await s.waitForText(`NORMAL  ${COUNT}/${COUNT}`);
  await headerShows(s, COUNT, "-");
  await waitRows(s, "back in ascii", 25);
  s.send("q");
  expect(await s.waitExit()).toBe(0);
}, 60_000);
