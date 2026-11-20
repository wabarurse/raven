import { expect, test } from "bun:test";
import { RESTORED } from "../kit/pty";
import { keys, quit, relaunchAndRead, startAndWrite, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();

test("a panic gives the terminal back and says why", async () => {
  const data = temp();
  const s = await startAndWrite(data, "typed before the crash", { RAVEN_TUI_FORCE_PANIC: "1" });
  await Bun.sleep(1500);
  expect(s.modes().alternateScreen && s.modes().mouseCapture).toBe(true);
  s.send(keys.F12);
  expect(await s.waitExit()).toBe(101);
  expect(s.modes()).toEqual(RESTORED);
  const screen = s.screen();
  expect(screen).toContain("forced panic");
  expect(screen).not.toContain("typed before the crash");
  const row = screen.split("\n").find((l) => l.includes("forced panic")) ?? " ";
  expect(row.startsWith(" ")).toBe(false);
  await relaunchAndRead(data, "typed before the crash");
}, 30_000);

test("F12 is an ordinary key without the switch", async () => {
  const s = await startAndWrite(temp(), "still here");
  s.send(keys.F12);
  s.send("!");
  await s.waitForText("still here!");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
