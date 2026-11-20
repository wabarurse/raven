import { expect, test } from "bun:test";
import { RESTORED } from "../kit/pty";
import { relaunchAndRead, startAndWrite, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();

const leavesCleanlyOn = async (signal: NodeJS.Signals): Promise<void> => {
  const data = temp();
  const text = `typed before ${signal}`;
  const s = await startAndWrite(data, text);
  s.signal(signal);
  expect(await s.waitExit()).toBe(0);
  expect(s.modes()).toEqual(RESTORED);
  await relaunchAndRead(data, text);
};

test("SIGTERM saves and restores the terminal", () => leavesCleanlyOn("SIGTERM"), 30_000);
test("SIGHUP saves and restores the terminal", () => leavesCleanlyOn("SIGHUP"), 30_000);
test("SIGINT saves and restores the terminal", () => leavesCleanlyOn("SIGINT"), 30_000);
