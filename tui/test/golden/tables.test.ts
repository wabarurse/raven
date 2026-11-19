import { expect, test } from "bun:test";
import { z } from "zod";
import { cellRanges, escapePipes, findMarkdownTables, serializeTable, splitTableRow, squared, type Align } from "../../src/core/tables";
import { expected } from "./load";

const Golden = z.object({
  split: z.array(z.object({ row: z.string(), cells: z.array(z.string()), escaped: z.string() })),
  find: z.array(z.object({ text: z.string(), tables: z.array(z.object({ source: z.string(), rows: z.array(z.array(z.string())), align: z.array(z.enum(["left", "center", "right"])), serialized: z.string() })) })),
  serialize: z.array(z.object({ rows: z.array(z.array(z.string())), align: z.array(z.string()), text: z.string() })),
});
const golden = expected("tables", Golden);

function align(name: string): Align {
  return name === "center" ? "center" : name === "right" ? "right" : "left";
}

test("rows split where the TypeScript splits them", () => {
  expect(golden.split.length).toBeGreaterThanOrEqual(20);
  for (const c of golden.split) {
    expect(splitTableRow(c.row)).toEqual(c.cells);
    expect(escapePipes(c.row)).toEqual(c.escaped);
  }
});

test("tables are found and written as the TypeScript does", () => {
  expect(golden.find.length).toBeGreaterThanOrEqual(12);
  for (const c of golden.find) {
    const ours = findMarkdownTables(c.text).map((t) => ({
      source: c.text.slice(t.from, t.to),
      rows: t.rows,
      align: t.align,
      serialized: serializeTable(t),
    }));
    expect(ours).toEqual(c.tables);
  }
});

test("a ragged table is written square", () => {
  for (const c of golden.serialize) {
    const table = { from: 0, to: 0, rows: c.rows, align: c.align.map(align) };
    expect(serializeTable(table)).toBe(c.text);
    expect(serializeTable(squared(table))).toBe(c.text);
  }
});

test("an empty cell keeps a place for the caret", () => {
  expect(cellRanges("|  | b |")).toEqual([{ start: 2, end: 2 }, { start: 5, end: 6 }]);
  expect(cellRanges("||")).toEqual([{ start: 1, end: 1 }]);
  expect(cellRanges("a|b")).toEqual([{ start: 0, end: 1 }, { start: 2, end: 3 }]);
  expect(cellRanges("  | é | x |  ")).toEqual([{ start: 4, end: 5 }, { start: 8, end: 9 }]);
});
