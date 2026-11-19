import { expect, test } from "bun:test";
import { chord, click, key, newNote, open, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, editorRows, fgAt } from "../kit/look";

function bullet(h: Harness, token: string): string {
  const row = editorRows(h).find((r) => r.includes(token));
  if (row === undefined) {
    throw new Error(`no row holds ${token}`);
  }
  return [...row.trimStart()][0] ?? "";
}

test("bullets alternate solid and hollow with each level of nesting", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  for (let depth = 0; depth < 4; depth++) {
    if (depth > 0) {
      key(h, "enter");
      key(h, "tab");
      typeText(h, `depth${String(depth)}-x`);
    } else {
      typeText(h, "- depth0-x");
    }
  }
  key(h, "enter");
  typeText(h, "cursor line");
  chord(h, "backTab", { shift: true });
  expect(text(h)).toBe("- depth0-x\n    - depth1-x\n        - depth2-x\n            - depth3-x\n        - cursor line");
  expect([0, 1, 2, 3].map((d) => bullet(h, `depth${String(d)}-x`))).toEqual(["\u2022", "\u25e6", "\u2022", "\u25e6"]);
  const rows = editorRows(h);
  expect(rows[1]).toBe("    \u25e6 depth1-x");
  expect(rows[2]).toBe("        \u2022 depth2-x");
  const [sx, sy] = cellOf(h, "\u2022 depth0");
  const [hx, hy] = cellOf(h, "\u25e6 depth1");
  expect(fgAt(h, sx, sy)).toBe(fgAt(h, hx, hy));
  expect(fgAt(h, sx, sy)).toBe(h.app.theme.muted);
  const [x, y] = cellOf(h, "depth1-x");
  click(h, x, y);
  chord(h, "backTab", { shift: true });
  const [cx, cy] = cellOf(h, "cursor line");
  click(h, cx, cy);
  expect(bullet(h, "depth1-x")).toBe("\u2022");
});

test("depth counts lists not spaces and numbered lists count too", () => {
  const body = "- a\n  - two spaces in\n    - four\n1. one\n   - under a number\n      1. numbered again\n         - deepest\nend";
  const h = Harness.withNotes(100, 30, [["lists", body]]);
  open(h, "lists");
  vim(h, "G");
  expect(editorRows(h)).toEqual(["\u2022 a", "  \u25e6 two spaces in", "    \u2022 four", "1. one", "   \u25e6 under a number", "      1. numbered again", "         \u25e6 deepest", "end"]);
});
