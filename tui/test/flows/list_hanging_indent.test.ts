import { expect, test } from "bun:test";
import { advance, click, key, newNote, open, screen, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, editorRows, textArea } from "../kit/look";

const LONG = "the quick brown fox jumps over the lazy dog and keeps running across the field until the sun goes down behind the hills";

function wrappedRows(h: Harness, token: string): [number, number[]] {
  const [textLeft, first] = cellOf(h, token);
  const area = textArea(h);
  const lines = screen(h).split("\n");
  const lefts: number[] = [];
  for (const line of lines.slice(first + 1)) {
    const row = [...line].slice(area.x).join("");
    if (row.trim() === "" || ["first-", "nested-", "task-", "ordered-", "plain-"].some((t) => row.includes(t))) {
      break;
    }
    lefts.push(area.x + (row.length - row.trimStart().length));
  }
  return [textLeft, lefts];
}

test("enter continues a nested bullet at the same indentation", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "- outer tok");
  key(h, "enter");
  key(h, "tab");
  typeText(h, "nested one");
  key(h, "enter");
  typeText(h, "nested two");
  key(h, "enter");
  key(h, "tab");
  typeText(h, "deeper");
  key(h, "enter");
  typeText(h, "deeper two");
  expect(editorRows(h)).toEqual(["\u2022 outer tok", "    \u25e6 nested one", "    \u25e6 nested two", "        \u2022 deeper", "        - deeper two"]);
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe("- outer tok\n    - nested one\n    - nested two\n        - deeper\n        - deeper two");
});

test("wrapped rows of a bullet start under its text not under the marker", () => {
  const h = Harness.withNotes(100, 60);
  newNote(h);
  const lines = [`- first-x ${LONG}`, `  - nested-x ${LONG}`, `  - [ ] task-x ${LONG}`, `1. ordered-x ${LONG}`, `plain-x ${LONG}`];
  lines.forEach((line, index) => {
    if (index > 0) {
      vim(h, "<CR><Esc>0DA");
    }
    typeText(h, line);
  });
  expect(text(h)).toBe(lines.join("\n"));
  const area = textArea(h);
  for (const item of ["first-x", "nested-x", "task-x", "ordered-x"]) {
    const [textLeft, lefts] = wrappedRows(h, item);
    expect(lefts.length).toBeGreaterThan(0);
    expect(textLeft).toBeGreaterThan(area.x);
    expect(lefts.every((l) => l === textLeft)).toBe(true);
  }
  const [plainLeft, plainLefts] = wrappedRows(h, "plain-x");
  expect(plainLefts.length).toBeGreaterThan(0);
  expect(plainLeft).toBe(area.x);
  expect(plainLefts.every((l) => l === area.x)).toBe(true);
  const [bulletX, y] = cellOf(h, "\u25e6 nested-x");
  const [before] = wrappedRows(h, "nested-x");
  expect(before).toBe(bulletX + 2);
  click(h, before, y);
  expect(editorRows(h).some((r) => r.startsWith("  - nested-x "))).toBe(true);
  const [nestedLeft, nestedLefts] = wrappedRows(h, "nested-x");
  expect(nestedLeft).toBe(before);
  expect(nestedLefts.length > 0 && nestedLefts.every((l) => l === nestedLeft)).toBe(true);
  const [rendered] = wrappedRows(h, "task-x");
  const [tx, ty] = cellOf(h, "task-x");
  click(h, tx, ty);
  const [revealed, taskLefts] = wrappedRows(h, "task-x");
  expect(revealed).toBe(rendered + 2);
  expect(taskLefts.length > 0 && taskLefts.every((l) => l === revealed)).toBe(true);
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe(lines.join("\n"));
});

test("list markers are drawn where their source is", () => {
  const body = `- bullet-x ${LONG}\n    - nested-x short\n1. ordered-x ${LONG}\nplain-x`;
  const h = Harness.withNotes(100, 40, [["markers", body]]);
  open(h, "markers");
  vim(h, "G");
  const area = textArea(h);
  const cases: [string, string, number][] = [["\u2022", "bullet-x", 0], ["\u25e6", "nested-x", 4], ["1.", "ordered-x", 0]];
  for (const [marker, token, indent] of cases) {
    const [mx, my] = cellOf(h, `${marker} ${token}`);
    const [tx, ty] = cellOf(h, token);
    expect(mx).toBe(area.x + indent);
    expect(tx).toBe(mx + [...marker].length + 1);
    expect(my).toBe(ty);
  }
});
