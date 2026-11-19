import { expect, test } from "bun:test";
import { emptyCarry, isListLine, scanLine, type Carry, type LineKind, type LineRecord } from "../../src/core/editor/scan";

function records(doc: string): LineRecord[] {
  let carry: Carry = emptyCarry();
  return doc.split("\n").map((line) => {
    const r = scanLine(line, carry);
    carry = r.carry;
    return r;
  });
}

function kinds(doc: string): LineKind[] {
  return records(doc).map((r) => r.kind);
}

test("classifies each block kind", () => {
  const doc = "# Title\n\nplain text\n### Third\n####### seven\n- item\n    * nested\n12. ordered\n- [ ] todo\n  - [x] done\n> quote\n---\n* * *\n| a | b |\n![[image.png]]\n![alt|240](http://x/y.png)\n#tag not heading\n-5 degrees";
  expect(kinds(doc)).toEqual([
    { t: "heading", level: 1 },
    { t: "blank" },
    { t: "paragraph" },
    { t: "heading", level: 3 },
    { t: "paragraph" },
    { t: "listItem", indent: 0, ordered: false },
    { t: "listItem", indent: 4, ordered: false },
    { t: "listItem", indent: 0, ordered: true },
    { t: "task", indent: 0, checked: false },
    { t: "task", indent: 2, checked: true },
    { t: "quote" },
    { t: "rule" },
    { t: "rule" },
    { t: "tableRow" },
    { t: "embed" },
    { t: "embed" },
    { t: "paragraph" },
    { t: "paragraph" },
  ]);
});

test("fences carry state and close only on a matching marker", () => {
  const t = (doc: string): string[] => kinds(doc).map((k) => k.t);
  expect(t("```rust\n# not a heading\n~~~\n```\nafter")).toEqual(["fenceOpen", "fenceBody", "fenceBody", "fenceClose", "paragraph"]);
  expect(t("~~~~\n```\n~~~\n~~~~~\nx")).toEqual(["fenceOpen", "fenceBody", "fenceBody", "fenceClose", "paragraph"]);
  expect(t("```\na\nb")).toEqual(["fenceOpen", "fenceBody", "fenceBody"]);
  expect(t("``` a ` b")).toEqual(["paragraph"]);
});

test("counts words per line", () => {
  expect(scanLine("- [ ] buy  milk", emptyCarry()).words).toBe(5);
  expect(scanLine("", emptyCarry()).words).toBe(0);
  expect(scanLine("```", { ...emptyCarry(), fence: { marker: "`", len: 3 } }).words).toBe(1);
});

test("list depth follows the item text column", () => {
  const depths = (doc: string): number[] => records(doc).map((r) => r.depth);
  expect(depths("- a\n    - b\n        - c\n    - d\n- e")).toEqual([1, 2, 3, 2, 1]);
  expect(depths("- a\n  - b\n    - c\n- d")).toEqual([1, 2, 3, 1]);
  expect(depths("1. a\n   - b\n2. c\n - d")).toEqual([1, 2, 1, 1]);
  expect(depths("- a\n\n  - b\n\ntext\n  - c")).toEqual([1, 0, 2, 0, 0, 1]);
  expect(depths("- a\nlazy\n  - b")).toEqual([1, 0, 2]);
  expect(depths("    - code\n- a\n      - text\n    - b")).toEqual([0, 1, 0, 2]);
  expect(depths("- a\n# heading\n  - b")).toEqual([1, 0, 1]);
  expect(depths("> - a\n>   - b\n> - c\n> text\n- d")).toEqual([1, 2, 1, 0, 1]);
  expect(depths("> - a\n\n>   - b")).toEqual([1, 0, 1]);
  expect(depths("- a\n  - b\n> - q\n  - c")).toEqual([1, 2, 1, 1]);
});

test("a comment stays open across lines until it is closed", () => {
  const open = (doc: string): boolean[] => records(doc).map((r) => r.carry.comment);
  expect(open("a %%b%% c\n%% start\nmiddle\nend %% x\ny")).toEqual([false, true, true, false, false]);
  expect(open("```\n%%\n```\nx")).toEqual([false, false, false, false]);
});

test("list line matches the TypeScript pattern", () => {
  for (const line of ["- a", "  * b", "+ c", "1. d", "23) e", "-", "\t- f"]) {
    expect(isListLine(line)).toBe(true);
  }
  for (const line of ["---", "-5", "text", "", "1.5", "1234567890. x", "#- x"]) {
    expect(isListLine(line)).toBe(false);
  }
});
