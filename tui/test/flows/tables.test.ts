import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { advance, chord, ex, flat, key, open, stored, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { boldAt, editorRows, modeName } from "../kit/look";
import { cell, choose, clickCell, cursorCell, menuItems, rightClick, tableRows } from "../kit/tables";

const TABLE = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
const GRID = ["intro", "", "\u250c\u2500\u2500\u2500\u2500\u2500\u2500\u252c\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2510", "\u2502 Name \u2502 Value \u2502", "\u251c\u2500\u2500\u2500\u2500\u2500\u2500\u253c\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2524", "\u2502 bold \u2502 plain \u2502", "\u2514\u2500\u2500\u2500\u2500\u2500\u2500\u2534\u2500\u2500\u2500\u2500\u2500\u2500\u2500\u2518", "", "outro"];

function opened(): Harness {
  const h = Harness.withNotes(120, 40, [["TZ Table", `intro\n\n${TABLE}\n\noutro`]]);
  open(h, "TZ Table");
  return h;
}

function saved(h: Harness): string {
  advance(h, AUTOSAVE_MS);
  return stored(h, "TZ Table") ?? "";
}

test("a table is a grid until the cursor enters it, then all of it is source", () => {
  const h = opened();
  expect(editorRows(h)).toEqual(GRID);
  const [x, y] = cell(h, 1, 0);
  expect(boldAt(h, x, y)).toBe(true);
  vim(h, "jj");
  expect(cursorCell(h)).toEqual([0, 0]);
  expect(editorRows(h).slice(2, 5)).toEqual(["| Name | Value |", "| --- | --- |", "| **bold** | plain |"]);
  vim(h, "jjj");
  expect(cursorCell(h)).toBeNull();
  expect(editorRows(h)).toEqual(GRID);
  clickCell(h, 1, 1);
  expect(cursorCell(h)).toEqual([1, 1]);
  expect(modeName(h)).toBe("NORMAL");
});

test("insert mode tabs between cells, adds a row at the end and esc aligns the columns", () => {
  const h = opened();
  clickCell(h, 1, 1);
  vim(h, "ea text");
  key(h, "tab");
  expect(cursorCell(h)).toEqual([2, 0]);
  typeText(h, "added");
  chord(h, "backTab", { shift: true });
  expect(cursorCell(h)).toEqual([1, 1]);
  key(h, "tab");
  key(h, "tab");
  expect(cursorCell(h)).toEqual([2, 1]);
  vim(h, "<Esc>");
  expect(saved(h)).toBe("intro\n\n| Name     | Value      |\n| -------- | ---------- |\n| **bold** | plain text |\n| added    |            |\n\noutro");
  vim(h, "u");
  expect(saved(h)).toBe(`intro\n\n${TABLE}\n\noutro`);
});

test("a right click or :table runs the row and column operations", () => {
  const h = opened();
  rightClick(h, 0, 1);
  expect(cursorCell(h)).toEqual([0, 1]);
  expect(menuItems(h)).toEqual(["insert row above (off)", "insert row below", "delete row (off)", "move row up (off)", "move row down (off)", "insert column left", "insert column right", "delete column", "move column left", "move column right (off)", "align left (off)", "align center", "align right"]);
  choose(h, "insert column right");
  expect(saved(h)).toBe("intro\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | plain |  |\n\noutro");
  vim(h, "jj");
  ex(h, "table align right");
  expect(saved(h)).toContain("---:");
  ex(h, "table");
  expect(flat(h)).toContain("table: insert row above");
  vim(h, "gg");
  ex(h, "table delete row");
  expect(flat(h)).toContain("the cursor is not in a table");
  expect((editorRows(h)[3] ?? "").split("\u2502").length - 1).toBe(4);
  expect(tableRows(h)).toBe(2);
});

test("raw shows every table as source", () => {
  const h = opened();
  ex(h, "set raw");
  expect(h.app.note?.editor.mode()).toBe("source");
  expect(editorRows(h)).toContain("| --- | --- |");
  ex(h, "set noraw");
  expect(editorRows(h)).toEqual(GRID);
});
