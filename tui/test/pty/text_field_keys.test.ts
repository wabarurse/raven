import { expect, test } from "bun:test";
import type { Session } from "../kit/pty";
import { keys, quit, startAndWrite, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const firstRow = (screen: string): string => (screen.split("\n")[5] ?? "").trim();
const waitRow = (s: Session, want: string): Promise<string> => s.waitFor(`the note to read ${JSON.stringify(want)}`, (x) => firstRow(x) === want);
const nap = (): Promise<void> => Bun.sleep(80);

type Terminal = { name: string; optionDelete: string; optionLeft: string; optionRight: string; cmdDelete: string };
const TERMINALS: Terminal[] = [
  { name: "ghostty", optionDelete: "\x1b[127;3u", optionLeft: "\x1bb", optionRight: "\x1bf", cmdDelete: "\x15" },
  { name: "legacy", optionDelete: "\x1b\x7f", optionLeft: "\x1bb", optionRight: "\x1bf", cmdDelete: "\x15" },
  { name: "kitty", optionDelete: "\x1b[127;3u", optionLeft: "\x1b[1;3D", optionRight: "\x1b[1;3C", cmdDelete: "\x1b[127;9u" },
  { name: "wezterm", optionDelete: "\x1b\x7f", optionLeft: "\x1b[1;5D", optionRight: "\x1b[1;5C", cmdDelete: "\x15" },
  { name: "iterm2", optionDelete: "\x17", optionLeft: "\x1bb", optionRight: "\x1bf", cmdDelete: "\x15" },
];

for (const t of TERMINALS) {
  test(`option delete, option arrows and cmd delete edit by word in ${t.name}`, async () => {
    const s = await startAndWrite(temp(), "alpha beta gamma");
    s.send(t.optionDelete);
    await waitRow(s, "alpha beta");
    expect(s.screen()).toContain("INSERT");
    s.send(t.optionLeft);
    await nap();
    s.send("X");
    await waitRow(s, "alpha Xbeta");
    s.send(t.optionLeft);
    await nap();
    s.send(t.optionLeft);
    await nap();
    s.send(t.optionRight);
    await nap();
    s.send("!");
    await waitRow(s, "alpha! Xbeta");
    s.send(t.cmdDelete);
    await nap();
    s.send(t.cmdDelete);
    await nap();
    s.send("<");
    const screen = await s.waitFor(`${t.name}: cmd+delete`, (x) => firstRow(x).startsWith("<"));
    expect(firstRow(screen)).toBe("< Xbeta");
    expect(screen).toContain("INSERT");
    await nap();
    s.send(keys.ESC);
    await s.waitForText("NORMAL");
    s.send("0");
    await nap();
    s.send(t.optionRight);
    await nap();
    s.send("ix");
    await waitRow(s, "< xXbeta");
    await nap();
    s.send(keys.ESC);
    await s.waitForText("NORMAL");
    s.send(t.optionLeft);
    await nap();
    s.send("iy");
    await waitRow(s, "y< xXbeta");
    await nap();
    s.send(keys.ESC);
    await s.waitForText("NORMAL");
    s.send(":set so=7 extra");
    await s.waitForText(":set so=7 extra");
    s.send(t.optionDelete);
    await s.waitFor(`${t.name}: the : line`, (x) => x.includes(":set so=7") && !x.includes("extra"));
    s.send(t.optionLeft);
    await nap();
    s.send("2");
    await s.waitForText(":set so=27");
    for (let i = 0; i < 3; i++) {
      s.send(t.optionLeft);
      await nap();
    }
    s.send(t.optionRight);
    await nap();
    s.send(" nu");
    await s.waitForText(":set nu so=27");
    s.send("\r");
    s.send(":garbage here");
    await s.waitForText(":garbage here");
    s.send(t.cmdDelete);
    await nap();
    s.send(t.cmdDelete);
    await nap();
    s.send("set so?\r");
    await s.waitForText("scrolloff=27");
    await quit(s);
    expect(await s.waitExit()).toBe(0);
  }, 30_000);
}

test("esc then backspace typed quickly leaves Insert mode and deletes nothing", async () => {
  for (const esc of ["\x1b", "\x1b[27u"]) {
    const s = await startAndWrite(temp(), "one two three");
    await nap();
    s.send(esc);
    await nap();
    s.send("\x7f");
    await s.waitForText("NORMAL");
    await nap();
    s.send("x");
    await waitRow(s, "one two thre");
    await quit(s);
    expect(await s.waitExit()).toBe(0);
  }
}, 30_000);
