import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { NOTE } from "../../src/app/screens/ids";
import { alignedTable, findMarkdownTables } from "../../src/core/tables";
import { advance, click, open, stored, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { editorRows, textArea } from "../kit/look";
import { clickCell, cursorCell, tableRows } from "../kit/tables";

const TABLE = "| Header | Second |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |";
const TITLE = "Table navigation";

function opened(doc: string): Harness {
  const h = Harness.withNotes(120, 40, [[TITLE, doc]]);
  open(h, TITLE);
  return h;
}

function content(h: Harness): string {
  advance(h, AUTOSAVE_MS);
  return stored(h, TITLE) ?? "";
}

function aligned(table: string): string {
  const found = findMarkdownTables(table)[0];
  if (found === undefined) {
    throw new Error("a table");
  }
  return alignedTable(found);
}

function clickBelow(h: Harness, gap: number): void {
  const area = textArea(h);
  const rows = editorRows(h).length;
  click(h, area.x + 20, Math.min(area.y + rows - 1 + gap, area.y + area.height - 1));
}

function clickLine(h: Harness, line: string): void {
  const area = textArea(h);
  const row = editorRows(h).indexOf(line);
  if (row < 0) {
    throw new Error(`${line} is on screen`);
  }
  click(h, area.x + 1, area.y + row);
}

test("clicking below a final table creates an editable line", () => {
  const cases: [string, number][] = [["before\n\n", 0], ["before\n\n", 2], ["", 2], ["before\n\n", 16]];
  for (const [prefix, gap] of cases) {
    const doc = `${prefix}${TABLE}`;
    const h = opened(doc);
    if (prefix !== "") {
      expect(tableRows(h)).toBeGreaterThanOrEqual(3);
    }
    clickBelow(h, gap);
    expect(h.app.focus).toBe(NOTE);
    if (prefix === "") {
      expect(cursorCell(h)?.[0]).toBe(2);
      vim(h, "oparagraph<Esc>");
    } else {
      expect(cursorCell(h)).toBeNull();
      vim(h, "Aparagraph<Esc>");
    }
    expect(content(h)).toBe(`${doc}\nparagraph`);
    expect(tableRows(h)).toBe(3);
  }
});

test("clicking below a table reaches the trailing text", () => {
  for (const suffix of ["\n", "\n\n", "\n\nafter"]) {
    const doc = `before\n\n${TABLE}${suffix}`;
    const h = opened(doc);
    clickBelow(h, 6);
    expect(cursorCell(h)).toBeNull();
    vim(h, "Aparagraph<Esc>");
    expect(content(h)).toBe(`${doc}paragraph`);
  }
});

test("j and k walk text, the table and text again", () => {
  const h = opened(`before\n\n${TABLE}\n\nafter`);
  vim(h, "jj");
  expect(cursorCell(h)).toEqual([0, 0]);
  expect(editorRows(h)).toContain("| Header | Second |");
  vim(h, "jj");
  expect(cursorCell(h)).toEqual([1, 0]);
  vim(h, "f|w");
  expect(cursorCell(h)).toEqual([1, 1]);
  vim(h, "jjj");
  expect(cursorCell(h)).toBeNull();
  expect(tableRows(h)).toBeGreaterThanOrEqual(3);
  vim(h, "kk");
  expect(cursorCell(h)?.[0]).toBe(2);
});

test("edits in two cells and the text after are all saved and aligned", () => {
  const h = opened(`before\n\n${TABLE}\n\nafter`);
  clickCell(h, 1, 0);
  vim(h, "ea one<Esc>");
  clickLine(h, "after");
  clickCell(h, 1, 1);
  expect(cursorCell(h)).toEqual([1, 1]);
  vim(h, "ea two<Esc>");
  clickLine(h, "after");
  vim(h, "A three<Esc>");
  const table = TABLE.replace("alpha", "alpha one").replace("bravo", "bravo two");
  expect(content(h)).toBe(`before\n\n${aligned(table)}\n\nafter three`);
});

test("a table-only note is left alone by keys that change nothing", () => {
  const h = opened(TABLE);
  vim(h, "jjjkkk0$gg<Esc><Esc>");
  expect(content(h)).toBe(TABLE);
});

test("clicks in formatted cells place the cursor on the source", () => {
  const table = "| Name | Value |\n| --- | --- |\n| **bold** | `code` |";
  const h = opened(`before\n\n${table}`);
  clickCell(h, 1, 1);
  expect(cursorCell(h)).toEqual([1, 1]);
  vim(h, "ix<Esc>u");
  expect(content(h)).toBe(`before\n\n${table}`);
});
