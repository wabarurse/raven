import { expect, test } from "bun:test";
import { quit, startAndWrite, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();

const SIZES: [number, number][] = [[1, 1], [3, 2], [10, 1], [1, 10]];
const statusRow = (screen: string): number => screen.split("\n").findIndex((l) => l.startsWith(" INSERT"));

test("the screen follows the terminal size", async () => {
  const text = "a line that wraps once the terminal gets narrow";
  const s = await startAndWrite(temp(), text);
  expect(statusRow(s.screen())).toBe(28);
  s.resize(60, 16);
  let screen = await s.waitFor("the status row on row 14", (x) => statusRow(x) === 14);
  expect(screen).toContain("new note (1)");
  expect(screen.split("\n").every((l) => [...l].length <= 60)).toBe(true);
  s.resize(30, 10);
  screen = await s.waitFor("the status row on row 8", (x) => statusRow(x) === 8);
  expect((screen.split("\n").find((l) => l.trim() !== "") ?? "").trim()).toBe("new note (1)");
  s.send("!");
  s.resize(140, 40);
  screen = await s.waitFor("the status row on row 38", (x) => statusRow(x) === 38);
  expect(screen).toContain(`${text}!`);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);

test("a tiny terminal does not crash it", async () => {
  const s = await startAndWrite(temp(), "tiny");
  for (const [cols, rows] of SIZES) {
    s.resize(cols, rows);
    s.send("x");
    await Bun.sleep(60);
  }
  s.resize(100, 30);
  await s.waitForText("tinyxxxx");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
