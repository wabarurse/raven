import { expect, test } from "bun:test";
import type { Session } from "../kit/pty";
import { keys, quit, seedNotes, start, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const ROWS = 30;

const roomUnder = (screen: string, text: string): [number, number] | null => {
  const lines = screen.split("\n");
  while (lines.length < ROWS) {
    lines.push("");
  }
  const at = lines.findIndex((l) => l.trim() === text);
  if (at === -1) {
    return null;
  }
  let empty = 0;
  while (at + 1 + empty < lines.length && (lines[at + 1 + empty] ?? "").trim() === "") {
    empty += 1;
  }
  return [at, empty];
};

const waitRoom = async (s: Session, text: string, mode: string): Promise<[number, number]> => {
  await s.waitFor(text, (x) => roomUnder(x, text) !== null && x.includes(mode));
  await Bun.sleep(100);
  const room = roomUnder(s.screen(), text);
  if (room === null) {
    throw new Error(`${text} not on screen:\n${s.screen()}`);
  }
  return room;
};

test("the last line keeps room under it while typing and the wheel scrolls past the end", async () => {
  const data = temp();
  seedNotes(data, [["long", Array.from({ length: 120 }, (_, i) => `row ${i + 1}`).join("\n")]]);
  const s = start(data, 90, ROWS);
  await s.waitForText("1 note");
  s.send(keys.ENTER);
  await s.waitForText("NORMAL  ln 1, col 1");
  s.send("G");
  expect((await waitRoom(s, "row 120", "NORMAL  ln 120"))[1]).toBe(5);
  s.send("A and more");
  expect((await waitRoom(s, "row 120 and more", "INSERT"))[1]).toBe(5);
  for (let n = 1; n <= 8; n++) {
    s.send(`\rtyped ${n}`);
    expect((await waitRoom(s, `typed ${n}`, "INSERT"))[1]).toBe(5);
  }
  await Bun.sleep(80);
  s.send(keys.ESC);
  await s.waitForText("NORMAL  ln 128");
  const [startAt] = await waitRoom(s, "typed 8", "NORMAL");
  s.send("\x1b[<65;20;10M");
  await s.waitFor("a notch", (x) => roomUnder(x, "typed 8")?.[0] === startAt - 3);
  expect((await waitRoom(s, "typed 8", "NORMAL"))[0]).toBe(startAt - 3);
  for (let i = 0; i < 10; i++) {
    s.send("\x1b[<65;20;10M");
  }
  await Bun.sleep(300);
  const room = roomUnder(s.screen(), "typed 8");
  expect(room).not.toBeNull();
  const [at, empty] = room ?? [0, 0];
  expect(empty >= 10 && at < ROWS / 2 + 3 && at > 3).toBe(true);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
