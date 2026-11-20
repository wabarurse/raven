import { expect, test } from "bun:test";
import type { Mode } from "../../src/core/editor/core";
import { modesFromSetting } from "../../src/app/screens/open";
import { advance, chord, ctrl, ex, flat, key, newNote, open, pages, screen, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, count, cursorLine, editorRows, modeName, styleAt } from "../kit/look";

const NOTE_TEXT = "# Plans\n\nSome **bold** text and a [link](https://x.y).\n\n- first\n    - second\n- [ ] todo\n\n> a quote\n\n```rust\nconst x = 1;\n```\n\nend";

const mode = (h: Harness): Mode | null => h.app.note?.editor.mode() ?? null;

test("a note opens in live preview and the caret line shows its source", () => {
  const h = Harness.withNotes(120, 40, [["plans", NOTE_TEXT]]);
  open(h, "plans");
  expect(mode(h)).toBe("live");
  expect(screen(h)).toContain("live preview");
  expect(editorRows(h)).toEqual(["# Plans", "─", "", "Some bold text and a link.", "", "• first", "    ◦ second", "☐ todo", "", "▎ a quote", "", "", "const x = 1;", "", "", "end"]);
  vim(h, "jj");
  let rows = editorRows(h);
  expect(rows[0]).toBe("Plans");
  expect(rows[3]).toBe("Some **bold** text and a [link](https://x.y).");
  vim(h, "jj");
  rows = editorRows(h);
  expect(rows[3]).toBe("Some bold text and a link.");
  expect(rows[5]).toBe("- first");
  vim(h, "A *item*<Esc>");
  expect(editorRows(h)[5]).toBe("- first *item*");
  vim(h, "k");
  expect(editorRows(h)[5]).toBe("• first item");
  expect(text(h)).toContain("- first *item*\n");
  vim(h, "jVj");
  rows = editorRows(h);
  expect([rows[5], rows[6]]).toEqual(["- first *item*", "    - second"]);
  expect(rows[7]).toBe("☐ todo");
});

test("set raw shows the source and the choice is kept per note", () => {
  const h = Harness.withNotes(120, 40, [["plans", NOTE_TEXT], ["other", "plain"]]);
  open(h, "plans");
  ex(h, "set raw");
  expect(mode(h)).toBe("source");
  expect(screen(h)).toContain("source mode");
  expect(editorRows(h).join("\n")).toBe(NOTE_TEXT);
  const id = h.app.note?.id ?? "";
  expect(h.settings.at(-1)).toEqual(["twozero.notes.modes", { [id]: "source" }]);
  open(h, "other");
  expect(mode(h)).toBe("live");
  open(h, "plans");
  expect(mode(h)).toBe("source");
  ex(h, "set noraw");
  expect(mode(h)).toBe("live");
  expect(h.settings.at(-1)).toEqual(["twozero.notes.modes", {}]);
  ex(h, "set");
  expect(flat(h)).toContain("noraw nonu wrap");
  const modes = modesFromSetting({ [id]: "read" });
  const again = h.relaunch();
  again.app.modes = modes;
  open(again, "plans");
  expect(mode(again)).toBe("live");
});

test("the formatting keys wrap the selection and unwrap it again", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "word");
  const cases: [string, { ctrl?: boolean; shift?: boolean; alt?: boolean }, string][] = [
    ["b", { ctrl: true }, "**word**"],
    ["i", { ctrl: true }, "*word*"],
    ["k", { ctrl: true }, "[word](https://)"],
    ["H", { ctrl: true, shift: true }, "==word=="],
    ["/", { ctrl: true }, "%%word%%"],
    ["i", { alt: true }, "*word*"],
    ["h", { alt: true }, "==word=="],
    ["7", { ctrl: true }, "%%word%%"],
  ];
  for (const [k, mods, wrapped] of cases) {
    vim(h, "<Esc>0ve");
    chord(h, k, mods);
    expect(text(h)).toBe(wrapped);
    expect(modeName(h)).toBe("NORMAL");
    vim(h, "u");
    expect(text(h)).toBe("word");
  }
  vim(h, "A ");
  ctrl(h, "b");
  expect(text(h)).toBe("word **text**");
  typeText(h, "more");
  expect(text(h)).toBe("word **more**");
  key(h, "tab");
  expect(text(h)).toBe("word **more    **");
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe("word **more    **");
});

test("a typed fence is closed and the code is highlighted once left", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "before\n```");
  expect(text(h)).toBe("before\n```\n```");
  typeText(h, "rust\nconst x = 1;");
  expect(text(h)).toBe("before\n```rust\nconst x = 1;\n```");
  const [badgeX, badgeY] = cellOf(h, "rust");
  const [fenceX, fenceY] = cellOf(h, "```rust");
  expect(badgeY).toBe(fenceY);
  expect(badgeX).toBe(fenceX + 3);
  expect(count(h, "rust")).toBe(2);
  vim(h, "<Esc>Goafter<Esc>");
  expect(text(h)).toBe("before\n```rust\nconst x = 1;\n```\nafter");
  expect(editorRows(h)).toEqual(["before", "", "const x = 1;", "", "after"]);
  const [x, y] = cellOf(h, "const x");
  expect(styleAt(h, x, y).bg).toBe(h.app.theme.panel);
  expect(styleAt(h, x, y).fg).not.toBe(styleAt(h, x + 6, y).fg);
  vim(h, "ZZ");
  expect(pages(h)).toEqual(["list"]);
  expect(stored(h, "new note (1)")).toBe("before\n```rust\nconst x = 1;\n```\nafter");
});

test("slash searches with smart case and n walks the matches", () => {
  const body = "Alpha one\n\n**alpha** two\n\n- ALPHA three\nomega";
  const h = Harness.withNotes(120, 40, [["find", body]]);
  open(h, "find");
  vim(h, "/alpha");
  expect(modeName(h)).toBe("SEARCH");
  expect(screen(h).trimEnd().split("\n").at(-1)?.startsWith(" /alpha")).toBe(true);
  vim(h, "<CR>");
  expect(cursorLine(h)).toBe(2);
  expect(editorRows(h)).toContain("**alpha** two");
  vim(h, "n");
  expect(cursorLine(h)).toBe(4);
  vim(h, "n");
  expect(cursorLine(h)).toBe(0);
  vim(h, "N");
  expect(cursorLine(h)).toBe(4);
  vim(h, "gg/ALPHA<CR>");
  expect(cursorLine(h)).toBe(4);
  vim(h, "gg*");
  expect(cursorLine(h)).toBe(2);
  expect(text(h)).toBe(body);
  vim(h, "/nowhere<CR>");
  expect(flat(h)).toContain("E486");
  vim(h, "ggd/omega<CR>");
  expect(text(h)).toBe("omega");
});

test("enter and backspace work the list markup", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "1. one\ntwo\nthree");
  expect(text(h)).toBe("1. one\n2. two\n3. three");
  key(h, "enter");
  key(h, "enter");
  expect(text(h)).toBe("1. one\n2. two\n3. three\n");
  typeText(h, "- [ ] task\n");
  expect(text(h)).toBe("1. one\n2. two\n3. three\n- [ ] task\n- [ ] ");
  key(h, "backspace");
  expect(text(h)).toBe("1. one\n2. two\n3. three\n- [ ] task\n      ");
  key(h, "backspace");
  expect(text(h)).toBe("1. one\n2. two\n3. three\n- [ ] task\n");
  typeText(h, "> quote\nmore");
  expect(text(h).endsWith("> quote\n> more")).toBe(true);
});
