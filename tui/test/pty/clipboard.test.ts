import { expect, test } from "bun:test";
import { keys, quit, startAndWrite, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();

test("a yank goes out as OSC 52 and p puts it back", async () => {
  const s = await startAndWrite(temp(), "copy me");
  await Bun.sleep(80);
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("p");
  await s.waitForText("E353: Nothing in register");
  s.send("0yiw");
  const escape = `\x1b]52;c;${Buffer.from("copy").toString("base64")}\x07`;
  await s.waitFor("the yank to go out as OSC 52", () => s.rawText().includes(escape));
  s.send("$p");
  await s.waitForText("copy mecopy");
  s.send(keys.paste(" pasted"));
  await s.waitForText("copy mecopy pasted");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
