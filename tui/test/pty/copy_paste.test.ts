import { expect, test } from "bun:test";
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { STDERR_PROBE_ENV } from "../../src/runtime/run";
import type { Session } from "../kit/pty";
import { keys, quit, start, startAndWrite, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const firstRow = (screen: string): string => (screen.split("\n")[5] ?? "").trim();
const nap = (ms = 80): Promise<void> => Bun.sleep(ms);
const osc52 = (text: string): string => `\x1b]52;c;${Buffer.from(text).toString("base64")}\x07`;
const waitCopied = (s: Session, text: string): Promise<string> => s.waitFor(`${JSON.stringify(text)} as OSC 52`, () => s.rawText().includes(osc52(text)));
const mouse = (kind: "press" | "drag" | "release", column: number, row: number): string => {
  const button = kind === "drag" ? 32 : 0;
  return `\x1b[<${button};${column + 1};${row + 1}${kind === "release" ? "m" : "M"}`;
};
const ROW = 5;
const columnOf = (s: Session, word: string): number => (s.screen().split("\n")[ROW] ?? "").indexOf(word);
const drag = async (s: Session, from: number, to: number): Promise<void> => {
  s.send(mouse("press", from, ROW));
  await nap();
  s.send(mouse("drag", to, ROW));
  await nap();
  s.send(mouse("release", to, ROW));
};

test("a drag and cmd-c or a yank copy, and p and cmd-v paste", async () => {
  const s = await startAndWrite(temp(), "hello wide world");
  await nap();
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("\x1b[99;9u");
  await s.waitForText("select text first");
  s.send("yy");
  await waitCopied(s, "hello wide world\n");
  await s.waitForText("copied");
  let x = columnOf(s, "wide");
  s.send(mouse("press", x, ROW));
  await nap();
  s.send(mouse("drag", x + 2, ROW));
  s.send(mouse("drag", x + 4, ROW));
  await nap();
  s.send(mouse("release", x + 4, ROW));
  await s.waitForText("VISUAL");
  s.send("\x1b[99;9u");
  await waitCopied(s, "wide");
  await s.waitForText("copied");
  expect(firstRow(s.screen())).toBe("hello wide world");
  s.send("$p");
  await s.waitFor("the paste", (t) => firstRow(t) === "hello wide worldwide");
  s.send("A ");
  await s.waitForText("INSERT");
  s.send("\x1b[200~pasted [[text]] here\x1b[201~");
  await s.waitFor("the bracketed paste", (t) => firstRow(t) === "hello wide worldwide pasted [[text]] here");
  await nap();
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  x = columnOf(s, "pasted");
  await drag(s, x, x + 7);
  await s.waitForText("VISUAL");
  s.send("\x1b[120;9u");
  await waitCopied(s, "pasted ");
  await s.waitFor("the cut", (t) => firstRow(t) === "hello wide worldwide [[text]] here");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);

const stubClipboard = (data: TempData, fail: boolean): [string, string] => {
  const bin = join(data.path, "stub-bin");
  mkdirSync(bin, { recursive: true });
  const clip = join(data.path, "stub-clip");
  const log = join(data.path, "stub-log");
  const copy = fail ? "#!/bin/sh\ncat > /dev/null\necho 'pasteboard refused' >&2\nexit 1\n" : `#!/bin/sh\ncat > '${clip}'\ncat '${clip}' >> '${log}'\necho '<<end>>' >> '${log}'\n`;
  const paste = `#!/bin/sh\ncat '${clip}' 2>/dev/null\n`;
  for (const [name, body] of [["pbcopy", copy], ["pbpaste", paste]] satisfies [string, string][]) {
    writeFileSync(join(bin, name), body);
    chmodSync(join(bin, name), 0o755);
  }
  return [log, `${bin}:${process.env.PATH ?? ""}`];
};

const copies = (log: string): string[] => {
  let text = "";
  try {
    text = readFileSync(log, "utf8");
  } catch {
    text = "";
  }
  return text.split("<<end>>\n").filter((p) => p !== "");
};

const waitCopies = async (log: string, n: number): Promise<string[]> => {
  const deadline = Date.now() + 10_000;
  for (;;) {
    const found = copies(log);
    if (found.length >= n) {
      return found;
    }
    if (Date.now() > deadline) {
      throw new Error(`${n} copies never reached pbcopy: ${JSON.stringify(found)}`);
    }
    await nap(20);
  }
};

test("copies go through pbcopy every time and p reads pbpaste", async () => {
  const data = temp();
  const [log, path] = stubClipboard(data, false);
  const s = await startAndWrite(data, "alpha beta gamma", { PATH: path, RAVEN_TUI_CLIPBOARD: "system" });
  await nap();
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  for (let i = 0; i < 10; i++) {
    s.send("yy");
  }
  expect((await waitCopies(log, 10)).every((c) => c === "alpha beta gamma\n")).toBe(true);
  await waitCopied(s, "alpha beta gamma\n");
  await s.waitForText("copied");
  const x = columnOf(s, "beta");
  for (let n = 0; n < 3; n++) {
    await nap(600);
    await drag(s, x, x + 4);
    await s.waitForText("VISUAL");
    s.send("\x1b[99;9u");
    expect((await waitCopies(log, 11 + n)).at(-1)).toBe("beta");
    await s.waitForText("NORMAL");
  }
  s.send("$p");
  await s.waitFor("the paste", (t) => firstRow(t) === "alpha beta gammabeta");
  await nap(600);
  await drag(s, x, x + 5);
  await s.waitForText("VISUAL");
  s.send("\x1b[120;9u");
  expect((await waitCopies(log, 14)).at(-1)).toBe("beta ");
  await s.waitFor("the cut", (t) => firstRow(t) === "alpha gammabeta");
  const screen = s.screen();
  expect(screen.includes("clipboard is not available") || screen.includes("NSPasteboard")).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 60_000);

test("a failed copy says couldn't copy and nothing else", async () => {
  const data = temp();
  const [, path] = stubClipboard(data, true);
  const s = await startAndWrite(data, "some text", { PATH: path, RAVEN_TUI_CLIPBOARD: "system" });
  await nap();
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("yy");
  const screen = await s.waitForText("couldn't copy");
  expect(screen.includes("pasteboard refused") || screen.includes("not available")).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);

test("stderr written while the app runs goes to the log, not the screen", async () => {
  const data = temp();
  const probe = "2026-11-16 11:40:03.747 raven-tui[1:2] -[NSPasteboard _setData:forType:] returns false";
  const s = start(data, 100, 30, { [STDERR_PROBE_ENV]: probe });
  const before = await s.waitForText("no notes yet");
  const log = join(data.path, "logs", "raven-tui.log");
  const deadline = Date.now() + 10_000;
  for (;;) {
    let text = "";
    try {
      text = readFileSync(log, "utf8");
    } catch {
      text = "";
    }
    if (text.includes(probe)) {
      break;
    }
    if (Date.now() > deadline) {
      throw new Error("the probe never reached the log");
    }
    await nap(20);
  }
  await nap(200);
  const after = s.screen();
  expect(after).not.toContain("NSPasteboard");
  expect(after.split("\n").slice(1)).toEqual(before.split("\n").slice(1));
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);
