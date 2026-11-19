import { expect, test } from "bun:test";
import { setIconSet } from "../../src/core/icons";
import { noteAt } from "../../src/app/screens/list";
import { EMPTY } from "../../src/app/screens/listView";
import { COMMAND_ROW, GRAPH, LIST, NOTE } from "../../src/app/screens/ids";
import { lines as helpLines } from "../../src/app/shell/helpLines";
import type { Event } from "../../src/app/event";
import { keyEvent } from "../../src/app/keys";
import { advance, chord, click, ctrl, draw, event, ex, flat, key, mouse, newNote, open, pages, reload, resize, screen, stored, text, titles, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, modeName } from "../kit/look";

const pad = (n: number): string => String(n).padStart(2, "0");
const thirty = (): Harness => Harness.withNotes(80, 24, Array.from({ length: 30 }, (_, i): [string, string] => [`note ${pad(i + 1)}`, ""]));
const keys = (h: Harness, s: string): void => {
  for (const c of s) {
    if (c >= "A" && c <= "Z") {
      chord(h, c, { shift: true });
    } else {
      key(h, c);
    }
  }
};
const selectedTitle = (h: Harness): string | null => noteAt(h.app, h.app.list.selected)?.title ?? null;
const lineAt = (h: Harness, n: number): string => screen(h).split("\n")[n] ?? "";
const rowFlags = (h: Harness, title: string): [boolean, boolean] | null => {
  const r = h.store.db.query<{ is_pinned: number; is_deleted: number }, [string]>("SELECT is_pinned, is_deleted FROM notes WHERE title = ?1").get(title);
  return r === null ? null : [r.is_pinned !== 0, r.is_deleted !== 0];
};

test("the list is the first page with its header and two rows", () => {
  const h = Harness.withNotes(120, 40, [["budget", "#money"], ["reading list", ""]]);
  expect(pages(h)).toEqual(["list"]);
  expect(h.app.focus).toBe(LIST);
  const l = screen(h).split("\n");
  expect(l[0]?.startsWith(" raven   [notes]  hnotes")).toBe(true);
  expect(l[0]?.trimEnd().endsWith("2 notes")).toBe(true);
  expect([...(l[1] ?? "x")].every((c) => c === "─")).toBe(true);
  expect(l[2]?.startsWith(" \u{f0d7} today  2 notes")).toBe(true);
  expect(l[3]?.startsWith("▌ reading list")).toBe(true);
  expect(l[4]?.startsWith("  budget") && l[4].includes("#money")).toBe(true);
  expect(l[38]?.startsWith(" NORMAL  1/2")).toBe(true);
  expect(l[38]?.includes("⏎ open") && l[38].includes("? help")).toBe(true);
  resize(h, 80, 24);
  expect(screen(h)).not.toContain("#money");
});

test("vim motions walk the list with counts", () => {
  const h = thirty();
  const sel = (): number => h.app.list.selected;
  expect(selectedTitle(h)).toBe("note 30");
  keys(h, "j");
  expect(selectedTitle(h)).toBe("note 29");
  keys(h, "5j");
  expect(sel()).toBe(6);
  keys(h, "2k");
  expect(sel()).toBe(4);
  key(h, "down");
  key(h, "up");
  expect(sel()).toBe(4);
  keys(h, "G");
  expect(selectedTitle(h)).toBe("note 01");
  keys(h, "gg");
  expect(sel()).toBe(0);
  keys(h, "12G");
  expect(sel()).toBe(11);
  keys(h, "3gg");
  expect(sel()).toBe(2);
  keys(h, "99j");
  expect(sel()).toBe(29);
  keys(h, "4");
  expect(screen(h)).toContain("NORMAL  30/30  4");
  key(h, "esc");
  keys(h, "j");
  expect(sel()).toBe(29);
  keys(h, "gg0j");
  expect(sel()).toBe(1);
  keys(h, "gg");
  ctrl(h, "d");
  expect(sel()).toBe(9);
  ctrl(h, "u");
  expect(sel()).toBe(0);
  ctrl(h, "f");
  expect(sel()).toBe(19);
  ctrl(h, "b");
  expect(sel()).toBe(0);
  key(h, "end");
  expect(sel()).toBe(29);
  key(h, "home");
  expect(sel()).toBe(0);
  keys(h, "15G");
  draw(h);
  keys(h, "zt");
  expect(h.app.list.offset).toBe(15);
  keys(h, "zz");
  expect(h.app.list.offset).toBe(6);
  keys(h, "zb");
  expect(h.app.list.offset).toBe(0);
  expect(sel()).toBe(14);
  keys(h, "gx");
  expect(sel()).toBe(14);
});

test("enter, l and right open the note and q comes back", () => {
  const h = Harness.withNotes(120, 40, [["c", "third"], ["b", "second"], ["a", "first"]]);
  keys(h, "j");
  key(h, "enter");
  expect(pages(h)).toEqual(["list", "b"]);
  expect(h.app.focus).toBe(NOTE);
  expect(text(h)).toBe("second");
  expect(lineAt(h, 0).startsWith(" ‹ notes  \u{f023} b")).toBe(true);
  expect(screen(h)).toContain("NORMAL  ln 1, col 1");
  key(h, "esc");
  expect(pages(h)).toEqual(["list", "b"]);
  vim(h, "Q");
  expect(pages(h)).toEqual(["list"]);
  expect(h.app.focus).toBe(LIST);
  expect(h.app.note).toBeNull();
  expect(selectedTitle(h)).toBe("b");
  keys(h, "jl");
  expect(text(h)).toBe("third");
  ex(h, "q");
  keys(h, "gg");
  key(h, "right");
  expect(text(h)).toBe("first");
  const [x, y] = cellOf(h, "‹ notes");
  click(h, x + 1, y);
  expect(pages(h)).toEqual(["list"]);
  key(h, "esc");
  expect(h.quit).toBe(false);
});

test("a new note opens in the editor and tops the list", () => {
  const h = Harness.withNotes(120, 40);
  expect(screen(h)).toContain(EMPTY);
  chord(h, "A", { shift: true });
  expect(pages(h)).toEqual(["list", "new note (1)"]);
  expect(h.app.focus).toBe(NOTE);
  newNote(h);
  newNote(h);
  expect(titles(h)).toEqual(["new note (3)", "new note (2)", "new note (1)"]);
  vim(h, "<Esc>Q");
  expect(selectedTitle(h)).toBe("new note (3)");
});

test("tab toggles notes and hnotes and each keeps its row", () => {
  const h = Harness.withNotes(120, 40, [["a", ""], ["b", ""], ["c", ""]]);
  keys(h, "jj");
  key(h, "tab");
  expect(h.app.list.mode).toBe("hnotes");
  const s = screen(h);
  expect(lineAt(h, 0).startsWith(" raven   notes  [hnotes]")).toBe(true);
  expect(s.includes("loading handwritten notes") || s.includes("handwritten")).toBe(true);
  key(h, "tab");
  expect(h.app.list.mode).toBe("notes");
  expect(selectedTitle(h)).toBe("a");
});

test("slash searches the notes as you type and n walks the hits", () => {
  const h = Harness.withNotes(120, 40, [["groceries", "oat milk"], ["budget", "#money"], ["milk run", "#errand"], ["journal", ""]]);
  keys(h, "/");
  expect(h.app.focus).toBe(COMMAND_ROW);
  expect(lineAt(h, 39).startsWith(" /")).toBe(true);
  keys(h, "milk");
  expect(titles(h)).toEqual(["milk run", "groceries"]);
  expect(screen(h)).toContain("2 of 4 notes");
  key(h, "enter");
  expect(h.app.focus).toBe(LIST);
  expect(titles(h)).toEqual(["milk run", "groceries"]);
  expect(screen(h)).toContain("NORMAL  1/2  /milk");
  keys(h, "n");
  expect(selectedTitle(h)).toBe("groceries");
  keys(h, "n");
  expect(selectedTitle(h)).toBe("milk run");
  keys(h, "N");
  expect(selectedTitle(h)).toBe("groceries");
  key(h, "esc");
  expect(titles(h).length).toBe(4);
  keys(h, "/tag:money");
  expect(titles(h)).toEqual(["budget"]);
  key(h, "esc");
  expect(titles(h).length).toBe(4);
  keys(h, "/x");
  key(h, "backspace");
  key(h, "backspace");
  expect(h.app.focus).toBe(LIST);
  keys(h, "/zzz");
  expect(screen(h)).toContain("no matches for “zzz”");
});

test("dd trashes, u restores and the trash is a command", () => {
  const h = Harness.withNotes(120, 40, [["keep", ""], ["bin me", ""], ["top", ""]]);
  keys(h, "j");
  keys(h, "dd");
  expect(titles(h)).toEqual(["top", "keep"]);
  expect(rowFlags(h, "bin me")).toEqual([false, true]);
  expect(screen(h)).toContain("moved to trash · u to undo");
  keys(h, "u");
  expect(titles(h)).toEqual(["bin me", "top", "keep"]);
  expect(selectedTitle(h)).toBe("bin me");
  keys(h, "dd");
  ex(h, "trash");
  expect(h.app.list.mode).toBe("trash");
  expect(lineAt(h, 0)).toContain("[trash]");
  expect(titles(h)).toEqual(["bin me"]);
  key(h, "enter");
  expect(titles(h)).toEqual([]);
  expect(screen(h)).toContain("nothing in trash.");
  keys(h, "q");
  expect(h.app.list.mode).toBe("notes");
  expect(h.quit).toBe(false);
  keys(h, "gg");
  keys(h, "dd");
  ex(h, "trash");
  keys(h, "dd");
  expect(screen(h)).toContain("delete “bin me” forever? y/n");
  keys(h, "n");
  expect(titles(h)).toEqual(["bin me"]);
  keys(h, "dd");
  keys(h, "y");
  expect(titles(h)).toEqual([]);
  expect(rowFlags(h, "bin me")).toBeNull();
  key(h, "esc");
  expect(h.app.list.mode).toBe("trash");
  ex(h, "q");
  expect(h.app.list.mode).toBe("notes");
});

test("yy copies a wiki link to the selected note", () => {
  const h = Harness.withNotes(120, 40, [["budget", ""]]);
  keys(h, "yy");
  expect(h.copied).toEqual(["[[budget]]"]);
  expect(screen(h)).toContain("copied [[budget]]");
});

test("M opens the graph and the back stack unwinds", () => {
  const h = Harness.withNotes(120, 40, [["Hub", "[[Spoke]]"], ["Spoke", "[[Hub]]"]]);
  keys(h, "M");
  expect(pages(h)).toEqual(["list", "graph"]);
  expect(h.app.focus).toBe(GRAPH);
  keys(h, "q");
  expect(pages(h)).toEqual(["list"]);
  keys(h, "M");
  key(h, "tab");
  key(h, "enter");
  expect(pages(h).length).toBe(3);
  expect(pages(h).slice(0, 2)).toEqual(["list", "graph"]);
  vim(h, "-");
  expect(pages(h)).toEqual(["list", "graph"]);
  key(h, "esc");
  key(h, "esc");
  expect(pages(h)).toEqual(["list"]);
});

test("q, ZZ and colon q quit from the list and go back elsewhere", () => {
  let h = Harness.withNotes(120, 40, [["a", ""]]);
  keys(h, "q");
  expect(h.quit).toBe(true);
  h = Harness.withNotes(120, 40, [["a", ""]]);
  keys(h, "ZZ");
  expect(h.quit).toBe(true);
  h = Harness.withNotes(120, 40, [["a", ""]]);
  key(h, "enter");
  ex(h, "q");
  expect(pages(h)).toEqual(["list"]);
  expect(h.quit).toBe(false);
  ex(h, "q");
  expect(h.quit).toBe(true);
  h = Harness.withNotes(120, 40, [["a", ""]]);
  keys(h, "M");
  ex(h, "qa");
  expect(h.quit).toBe(true);
});

test("option space is no search any more", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", "a"], ["Beta", "b"]]);
  const meta: Event = { t: "key", key: keyEvent({ t: "char", c: " " }, { alt: true }) };
  const nbsp: Event = { t: "key", key: keyEvent({ t: "char", c: "\u{a0}" }) };
  for (const e of [meta, nbsp]) {
    event(h, e);
    expect(h.app.shell.popup).toBeNull();
    expect(h.app.focus).toBe(LIST);
  }
  expect(pages(h)).toEqual(["list"]);
  keys(h, "/");
  typeText(h, "bet");
  key(h, "enter");
  expect(titles(h)).toEqual(["Beta"]);
  key(h, "esc");
  open(h, "Alpha");
  event(h, meta);
  expect(h.app.shell.popup).toBeNull();
  expect(pages(h)).toEqual(["list", "Alpha"]);
  vim(h, "A");
  event(h, nbsp);
  expect(text(h)).toBe("a\u{a0}");
});

test("question mark lists the keys of the page from the key table", () => {
  const h = Harness.withNotes(120, 40, [["a", ""]]);
  keys(h, "?");
  expect(h.app.shell.popup?.t).toBe("help");
  const s = screen(h);
  expect(s.includes("keys · list") && s.includes("gg") && s.includes("ctrl-d")).toBe(true);
  const rows = helpLines(LIST).flatMap((l) => (l.t === "keys" ? [`${l.keys} ${l.does}`] : []));
  for (const row of ["dd ", "yy ", "zz ", "tab notes ↔ hnotes", ":trash ", ":settings ", "/ search this list"]) {
    expect(rows.some((l) => l.includes(row))).toBe(true);
  }
  expect(rows.some((l) => l.includes("alt-space"))).toBe(false);
  keys(h, "jjj");
  const popup = h.app.shell.popup;
  expect(popup !== null && popup.t === "help" ? popup.scroll : -1).toBe(3);
  keys(h, "?");
  expect(h.app.shell.popup).toBeNull();
  keys(h, "M");
  keys(h, "?");
  expect(screen(h)).toContain("keys · graph");
  key(h, "esc");
  expect(h.app.focus).toBe(GRAPH);
});

test("the command row runs, completes, remembers and says what it does not know", () => {
  const h = thirty();
  keys(h, ":");
  expect(h.app.focus).toBe(COMMAND_ROW);
  keys(h, "sett");
  key(h, "tab");
  expect(screen(h)).toContain(":settings");
  key(h, "enter");
  expect(h.edits).toBe(1);
  ex(h, "frobnicate");
  expect(screen(h)).toContain("not a command: frobnicate");
  ex(h, "7");
  expect(h.app.list.selected).toBe(6);
  keys(h, ":");
  key(h, "up");
  expect(screen(h)).toContain(":7");
  key(h, "up");
  expect(screen(h)).toContain(":frobnicate");
  key(h, "up");
  expect(screen(h)).toContain(":settings");
  key(h, "esc");
  expect(h.app.focus).toBe(LIST);
  const sent = h.syncSent.length;
  ex(h, "sync");
  expect(h.syncSent.length).toBe(sent);
  ex(h, "settings check");
  expect(flat(h)).toContain("settings.toml ok");
  keys(h, "j");
  expect(flat(h)).not.toContain("settings.toml ok");
  key(h, "enter");
  keys(h, ":");
  expect(modeName(h)).toBe("COMMAND");
  typeText(h, "set");
  expect(screen(h).trimEnd().split("\n").at(-1)?.startsWith(" :set")).toBe(true);
  key(h, "esc");
  expect(h.app.focus).toBe(NOTE);
  expect(modeName(h)).toBe("NORMAL");
});

test("the mouse selects, opens, toggles and scrolls", () => {
  const h = thirty();
  let [x, y] = cellOf(h, "note 28");
  click(h, x, y);
  expect(selectedTitle(h)).toBe("note 28");
  expect(pages(h)).toEqual(["list"]);
  advance(h, 1000);
  click(h, x, y);
  expect(pages(h)).toEqual(["list", "note 28"]);
  vim(h, "Q");
  [x, y] = cellOf(h, "note 25");
  click(h, x, y);
  click(h, x, y);
  expect(pages(h)).toEqual(["list", "note 25"]);
  vim(h, "Q");
  [x, y] = cellOf(h, "hnotes");
  click(h, x + 1, y);
  expect(h.app.list.mode).toBe("hnotes");
  [x, y] = cellOf(h, "notes");
  click(h, x + 1, y);
  expect(h.app.list.mode).toBe("notes");
  for (let i = 0; i < 3; i++) {
    mouse(h, { t: "scrollDown" }, 10, 10);
  }
  expect(h.app.list.offset).toBe(9);
  keys(h, "j");
  draw(h);
  expect(h.app.list.offset).toBeLessThanOrEqual(h.app.list.lineOf(h.app.list.selected));
});

test("quitting saves the open note first", () => {
  const h = Harness.withNotes(120, 40, [["a", ""]]);
  key(h, "enter");
  vim(h, "iunsaved<Esc>");
  ex(h, "qa");
  expect(h.quit).toBe(true);
  expect(stored(h, "a")).toBe("unsaved");
});

const assertNoRowMarked = (h: Harness): void => {
  const s = screen(h);
  expect(s.includes("\u{f023}") || s.includes("\u{f0ac}")).toBe(false);
  let rows = 0;
  for (const line of s.split("\n").slice(2)) {
    const chars = [...line];
    if (!chars.slice(2).join("").startsWith("row ")) {
      continue;
    }
    expect((chars[0] === "▌" || chars[0] === " ") && chars[1] === " ").toBe(true);
    rows += 1;
  }
  expect(rows).toBeGreaterThanOrEqual(10);
};

const assertHeaderMarked = (h: Harness, title: string, mark: string): void => {
  open(h, title);
  expect(lineAt(h, 0)).toContain(`‹ notes  ${mark} ${title}`);
  vim(h, "Q");
  expect(pages(h)).toEqual(["list"]);
};

test("share marks are in the editor header and never on list rows", () => {
  const names = Array.from({ length: 40 }, (_, i) => `row ${pad(i + 1)}`);
  const h = Harness.withNotes(120, 40, names.map((t): [string, string] => [t, "#tag text"]));
  const publicOnes = names.filter((_, i) => i % 5 === 0);
  for (const t of publicOnes) {
    h.store.db.run("UPDATE notes SET is_public = 1 WHERE title = ?1", [t]);
  }
  reload(h);
  assertNoRowMarked(h);
  keys(h, "7j");
  assertNoRowMarked(h);
  mouse(h, { t: "scrollDown" }, 10, 10);
  mouse(h, { t: "scrollDown" }, 10, 10);
  assertNoRowMarked(h);
  keys(h, "G");
  assertNoRowMarked(h);
  assertHeaderMarked(h, "row 02", "\u{f023}");
  assertHeaderMarked(h, "row 06", "\u{f0ac}");
  assertNoRowMarked(h);
  resize(h, 80, 24);
  keys(h, "gg");
  assertNoRowMarked(h);
  setIconSet("ascii");
  try {
    resize(h, 120, 40);
    assertNoRowMarked(h);
    assertHeaderMarked(h, "row 02", "-");
    assertHeaderMarked(h, "row 11", "@");
  } finally {
    setIconSet("nerd");
  }
});

test("option delete erases a word on the search row", () => {
  const h = Harness.withNotes(100, 30, [["garden plan", ""], ["garden notes", ""]]);
  key(h, "/");
  typeText(h, "garden plan");
  expect(h.app.list.filter).toBe("garden plan");
  chord(h, "backspace", { alt: true });
  expect(h.app.list.filter).toBe("garden ");
  ctrl(h, "w");
  expect(h.app.list.filter).toBe("");
});
