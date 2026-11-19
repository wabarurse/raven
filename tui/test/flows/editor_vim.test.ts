import { expect, test } from "bun:test";
import { lines as helpLines } from "../../src/app/shell/helpLines";
import { NOTE } from "../../src/app/screens/ids";
import { chord, ex, flat, key, open, pages, screen, stored, text, titles, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { caret, cursorLine, modeName } from "../kit/look";

const notes = (): Harness =>
  Harness.withNotes(120, 40, [
    ["Plan", "plan line one\nplan line two"],
    ["Hub", "see [[Plan]] and https://example.com/x\nsecond"],
    ["Other", "links to [[Hub]] too"],
  ]);

const title = (h: Harness): string => h.app.note?.title ?? "";

test("the status row names the mode", () => {
  const h = notes();
  open(h, "Hub");
  const status = (): string => screen(h).split("\n")[38] ?? "";
  expect(status().startsWith(" NORMAL  ln 1, col 1")).toBe(true);
  const modes: [string, string][] = [
    ["i", "INSERT"],
    ["<Esc>v", "VISUAL"],
    ["<Esc>V", "V-LINE"],
    ["<Esc><C-v>", "V-BLOCK"],
    ["<Esc>gR", "REPLACE"],
    ["<Esc>:", "COMMAND"],
    ["<Esc>/", "SEARCH"],
  ];
  for (const [keys, mode] of modes) {
    vim(h, keys);
    expect(status().startsWith(` ${mode}`)).toBe(true);
  }
  vim(h, "<Esc>");
  vim(h, "2d");
  expect(status()).toContain("2d");
  vim(h, "<Esc>qa");
  expect(status()).toContain("recording @a");
  vim(h, "q");
});

test("shift k peeks at the linked note and q and minus go back", () => {
  const h = notes();
  open(h, "Hub");
  vim(h, "fP");
  vim(h, "K");
  const popup = h.app.shell.popup;
  expect(popup !== null && popup.t === "peek" && popup.title === "Plan").toBe(true);
  const s = screen(h);
  expect(s.includes("plan line one") && s.includes("PEEK")).toBe(true);
  key(h, "esc");
  expect(h.app.shell.popup).toBeNull();
  expect(title(h)).toBe("Hub");
  vim(h, "j0K");
  expect(flat(h)).toContain("no link under the cursor");
  vim(h, "Q");
  expect(pages(h)).toEqual(["list"]);
  open(h, "Hub");
  vim(h, "-");
  expect(pages(h)).toEqual(["list"]);
});

test("links are followed and ctrl o, ctrl i and ctrl caret walk back across notes", () => {
  const h = notes();
  open(h, "Hub");
  vim(h, "fPgd");
  expect(title(h)).toBe("Plan");
  expect(pages(h)).toEqual(["list", "Plan"]);
  vim(h, "j");
  vim(h, "<C-o>");
  expect(title(h)).toBe("Hub");
  expect(caret(h)).toBe(6);
  key(h, "tab");
  expect(title(h)).toBe("Plan");
  vim(h, "<C-^>");
  expect(title(h)).toBe("Hub");
  vim(h, "<C-^>");
  expect(title(h)).toBe("Plan");
  ex(h, "e oth");
  expect(title(h)).toBe("Other");
  vim(h, "<C-o>");
  expect(title(h)).toBe("Plan");
  ex(h, "e Brand new");
  expect(title(h)).toBe("Brand new");
  expect(titles(h)).toContain("Brand new");
});

test("gx opens the web address and gr lists the backlinks", () => {
  const h = notes();
  open(h, "Hub");
  vim(h, "fhgx");
  expect(h.opened).toEqual(["https://example.com/x"]);
  vim(h, "gr");
  expect(pages(h)).toEqual(["list"]);
  expect(titles(h)).toEqual(["Other"]);
  expect(screen(h)).toContain("→ Hub");
  key(h, "q");
  expect(pages(h)).toEqual(["list", "Hub"]);
  expect(titles(h).length).toBe(3);
  vim(h, "gr");
  key(h, "enter");
  expect(title(h)).toBe("Other");
  ex(h, "e Brand");
  vim(h, "gr");
  expect(flat(h)).toContain("no notes link here");
});

test("colon commands set line numbers, write and suspend", () => {
  const h = notes();
  open(h, "Plan");
  ex(h, "set nu");
  const row = (needle: string): string => (screen(h).split("\n").find((l) => l.includes(needle)) ?? "").trimStart();
  expect(row("plan line one").startsWith("1   plan line one")).toBe(true);
  expect(row("plan line two").startsWith("2   plan line two")).toBe(true);
  ex(h, "set rnu");
  vim(h, "j");
  expect(row("plan line one").startsWith("1   plan line one")).toBe(true);
  expect(row("plan line two").startsWith("2   plan line two")).toBe(true);
  ex(h, "set nonu");
  expect(row("plan line one").startsWith("plan line one")).toBe(true);
  ex(h, "set nowrap");
  expect(flat(h)).toContain("nowrap is not available");
  vim(h, "A!<Esc>");
  ex(h, "w");
  expect(stored(h, "Plan")).toBe("plan line one\nplan line two!");
  ex(h, "sus");
  expect(h.suspended).toBe(1);
  ex(h, "frobnicate");
  expect(flat(h)).toContain("not a command: frobnicate");
});

test("tab on the colon line completes names, titles and options", () => {
  const h = notes();
  open(h, "Plan");
  const line = (): string | null => h.app.vim.engine.cmdline?.text ?? null;
  vim(h, ":ren");
  key(h, "tab");
  expect(line()).toBe("rename");
  vim(h, "<Esc>:e Ot");
  key(h, "tab");
  expect(line()).toBe("e Other");
  vim(h, "<Esc>:set rel");
  key(h, "tab");
  expect(line()).toBe("set relativenumber");
  vim(h, "<Esc>");
  vim(h, ":2d<CR>");
  expect(text(h)).toBe("plan line one");
});

test("insert mode puts a register and a fast escape j is escape then j", () => {
  const h = notes();
  open(h, "Plan");
  vim(h, "yiwo<C-r>\"<Esc>");
  expect(text(h)).toBe("plan line one\nplan\nplan line two");
  vim(h, "i");
  chord(h, "j", { alt: true });
  expect(modeName(h)).toBe("NORMAL");
  expect(cursorLine(h)).toBe(2);
  chord(h, "home", { ctrl: true });
  expect(cursorLine(h)).toBe(0);
  chord(h, "end", { ctrl: true });
  expect(cursorLine(h)).toBe(2);
});

test("question mark lists the editor's keys", () => {
  const h = notes();
  open(h, "Plan");
  key(h, "?");
  expect(h.app.shell.popup?.t).toBe("help");
  const rows = helpLines(NOTE).flatMap((l) => (l.t === "keys" ? [`${l.keys} ${l.does}`] : []));
  for (const wanted of ["R refine", "K peek", "Q  - back", "gR vim's replace mode", "u  ctrl-z undo", ":edit"]) {
    expect(rows.some((l) => l.startsWith(wanted))).toBe(true);
  }
});
