import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { accept } from "../../src/app/screens/complete";
import { NOTE } from "../../src/app/screens/ids";
import { advance, click, ex, key, newNote, open, screen, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, editorRows } from "../kit/look";

const popup = (h: Harness): string[] => h.app.note?.completion?.labels() ?? [];
const openTitle = (h: Harness): string => h.app.note?.title ?? "";

const pick = (h: Harness, label: string): void => {
  expect(popup(h)).toContain(label);
  const rows = screen(h).split("\n");
  let hit: [number, string] | null = null;
  rows.forEach((line, row) => {
    if (line.trimEnd().endsWith(label) && (label.startsWith("create") || !line.includes("create new note"))) {
      hit = [row, line];
    }
  });
  if (hit === null) {
    throw new Error(`${label} is not on screen`);
  }
  const [row, line]: [number, string] = hit;
  click(h, [...line.slice(0, line.lastIndexOf(label))].length + 1, row);
};

const rename = (h: Harness, title: string): void => {
  ex(h, "rename");
  typeText(h, title);
  key(h, "enter");
};

test("double brackets save readable local references and navigate", () => {
  const token = "wiki-1763000000000";
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, token);
  rename(h, token);
  newNote(h);
  rename(h, "Source note");
  typeText(h, "Source [[");
  expect(popup(h).length).toBeGreaterThan(0);
  typeText(h, token);
  expect(popup(h)[0]).toBe(token);
  expect(screen(h)).toContain(token);
  pick(h, token);
  expect(popup(h)).toEqual([]);
  expect(text(h)).toBe(`Source [[${token}]]`);
  key(h, "enter");
  typeText(h, "next");
  expect(editorRows(h)).toEqual([`Source ${token}`, "next"]);
  advance(h, AUTOSAVE_MS);
  expect(stored(h, "Source note")).toBe(`Source [[${token}]]\nnext`);
  let [x, y] = cellOf(h, `Source ${token}`);
  click(h, x + 9, y);
  expect(openTitle(h)).toBe(token);
  expect(text(h)).toBe(token);
  vim(h, "o");
  typeText(h, "[[Source");
  expect(popup(h)[0]).toBe("Source note");
  pick(h, "Source note");
  key(h, "enter");
  typeText(h, "return");
  expect(text(h)).toBe(`${token}\n[[Source note]]\nreturn`);
  [x, y] = cellOf(h, "Source note");
  click(h, x + 2, y);
  expect(openTitle(h)).toBe("Source note");
  expect(text(h)).toBe(`Source [[${token}]]\nnext`);
  expect(stored(h, token)).toBe(`${token}\n[[Source note]]\nreturn`);
});

test("the list is driven from the keyboard and escape closes it", () => {
  const h = Harness.withNotes(100, 30, [["Alpha", ""], ["Alpine", ""], ["Beta", "# Intro\n\ntext"], ["Source", ""]]);
  open(h, "Source");
  vim(h, "i");
  typeText(h, "[[Al");
  expect(popup(h)).toEqual(["Alpine", "Alpha", "create new note: Al"]);
  key(h, "down");
  key(h, "enter");
  expect(text(h)).toBe("[[Alpha]]");
  expect(popup(h)).toEqual([]);
  key(h, "enter");
  typeText(h, "[[Be");
  expect(popup(h).length).toBeGreaterThan(0);
  key(h, "esc");
  expect(popup(h)).toEqual([]);
  expect(text(h)).toBe("[[Alpha]]\n[[Be]]");
  expect(h.app.focus).toBe(NOTE);
  typeText(h, "ta#");
  expect(popup(h)).toEqual(["Beta#Intro"]);
  key(h, "enter");
  expect(text(h)).toBe("[[Alpha]]\n[[Beta#Intro]]");
  key(h, "enter");
  typeText(h, "[[");
  expect(popup(h).length).toBeGreaterThan(0);
  key(h, "up");
  key(h, "up");
  expect(popup(h).length).toBeGreaterThan(0);
  key(h, "home");
  expect(popup(h)).toEqual([]);
});

test("creates a local note from the list and inserts a navigable link", () => {
  const title = "New project 1763000000000";
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "Source [[");
  expect(popup(h)).toEqual(["new note (1)", "create new note"]);
  expect(screen(h)).toContain("create new note");
  typeText(h, title);
  const option = `create new note: ${title}`;
  expect(popup(h)).toEqual([option]);
  pick(h, option);
  expect(stored(h, title)).toBe("");
  expect(h.sent.filter((r) => r.t === "createForLink").length).toBe(1);
  expect(text(h)).toBe(`Source [[${title}]]`);
  key(h, "enter");
  typeText(h, "next");
  advance(h, AUTOSAVE_MS);
  const body = `Source [[${title}]]\nnext`;
  expect(stored(h, "new note (1)")).toBe(body);
  const [x, y] = cellOf(h, `Source ${title}`);
  click(h, x + 9, y);
  expect(openTitle(h)).toBe(title);
  expect(text(h)).toBe("");
  expect(screen(h)).toContain(title);
  open(h, "new note (1)");
  expect(text(h)).toBe(body);
});

test("a note created from the list is not linked when the text moved on", () => {
  const h = Harness.withNotes(100, 30);
  newNote(h);
  typeText(h, "see [[Plan");
  const before = text(h);
  const commands = accept(h.app);
  typeText(h, "!");
  h.carryOut(commands);
  expect(stored(h, "Plan")).toBe("");
  expect(text(h)).not.toBe(before);
  expect(text(h)).not.toContain("[[Plan]]!");
  expect(text(h)).toContain("Plan!");
});
