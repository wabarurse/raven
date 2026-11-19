import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { cellOfScreen, ex, keys, notesIn, quit, seedNotes, start, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const NOTE =
  "# Trip plan\n## Before leaving\n\nPack **light** and *early*; the ~~old~~ list is in [[Packing|the packing note]] and the\ntickets are at [the rail site](https://example.com/tickets) — ==do not forget== them.\n\n- book the hotel\n    - ask for a quiet room\n- [ ] buy tickets\n- [x] renew passport\n\n> Travel light, arrive early.\n\n```rust\nfn days() -> u32 { 7 }\n```\n\nlast line\n";
const DOWN = "\x1b[B";
const CTRL_B = "\x02";
const CTRL_L = "\x0c";

const rowWith = (screen: string, needle: string): string => {
  const row = screen.split("\n").find((l) => l.includes(needle));
  if (row === undefined) {
    throw new Error(`${needle} is not on screen:\n${screen}`);
  }
  return row;
};

test("a note is read, moved through, edited and switched between modes", async () => {
  const data = temp();
  seedNotes(data, [["trip", NOTE]]);
  const s = start(data, 110, 34);
  await s.waitForText("trip");
  s.send(keys.ENTER);
  await s.waitForText("live preview");
  let screen = await s.waitForText("last line");
  expect(screen).toContain("# Trip plan");
  expect(screen.includes("Before leaving") && !screen.includes("## Before")).toBe(true);
  expect(rowWith(screen, "Pack")).toContain("Pack light and early; the old list is in the packing note and the");
  expect(rowWith(screen, "tickets are")).toContain("tickets are at the rail site — do not forget them.");
  expect(screen).toContain("• book the hotel");
  expect(screen).toContain("    ◦ ask for a quiet room");
  expect(screen.includes("☐ buy tickets") && screen.includes("☑ renew passport")).toBe(true);
  expect(screen).toContain("▎ Travel light, arrive early.");
  expect(screen.includes("fn days() -> u32 { 7 }") && !screen.includes("```")).toBe(true);
  expect(rowWith(screen, "rust").trimEnd().endsWith("rust")).toBe(true);
  for (const raw of ["**", "~~", "==", "[[", "](", "- [", "> Travel"]) {
    expect(screen).not.toContain(raw);
  }
  const raw = s.rawText();
  for (const sgr of ["\x1b[1m", "\x1b[3m", "\x1b[4m", "\x1b[9m"]) {
    expect(raw).toContain(sgr);
  }
  s.send(DOWN);
  screen = await s.waitForText("## Before leaving");
  expect(!screen.includes("# Trip plan") && screen.includes("Trip plan")).toBe(true);
  s.send(DOWN);
  s.send(DOWN);
  screen = await s.waitForText("Pack **light** and *early*; the ~~old~~ list is in [[Packing|the packing");
  expect(screen).toContain("tickets are at the rail site — do not forget them.");
  expect(screen).not.toContain("## Before");
  s.send("A **now**");
  await s.waitForText("**now**");
  await Bun.sleep(80);
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  s.send("2k");
  screen = await s.waitFor("the edited line rendered", (x) => x.includes("the packing note and the now") && x.includes("## Before leaving"));
  let [x, y] = cellOfScreen(screen, "☐ buy tickets");
  s.send(keys.click(x, y));
  screen = await s.waitFor("both boxes ticked", (t) => t.includes("☑ buy tickets"));
  expect(screen).toContain("## Before leaving");
  [x, y] = cellOfScreen(screen, "buy tickets");
  s.send(keys.click(x + 2, y));
  await s.waitForText("- ☑ buy tickets");
  s.send(CTRL_L);
  await s.waitForText("- ☐ buy tickets");
  s.send("$viw");
  await s.waitForText("VISUAL");
  s.send(CTRL_B);
  expect(await s.waitForText("- ☐ buy **tickets**")).toContain("NORMAL");
  s.send("jjjjjj");
  screen = await s.waitForText("```rust");
  expect(screen.split("```").length - 1).toBe(2);
  s.send("jj");
  await s.waitFor("the block's fences hidden again", (t) => !t.includes("```"));
  await ex(s, "set raw");
  screen = await s.waitForText("source mode");
  for (const r of ["# Trip plan", "## Before leaving", "- [ ] buy **tickets**", "- [x] renew passport", "> Travel light", "```rust", "[[Packing|the packing"]) {
    expect(screen).toContain(r);
  }
  await ex(s, "set noraw");
  await s.waitForText("live preview");
  s.send("/tickets");
  await s.waitForText("SEARCH");
  s.send("\r");
  await s.waitForText("NORMAL  ln 5,");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  const expected = NOTE.replace("note]] and the\n", "note]] and the **now**\n").replace("- [ ] buy tickets", "- [ ] buy **tickets**");
  expect(notesIn(data)[0]?.content).toBe(expected);
  expect(readFileSync(join(data.path, "state.json"), "utf8")).toContain("twozero.notes.modes");
}, 60_000);
