import { expect, test } from "bun:test";
import { click, open, screen, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, cursorLine, textArea } from "../kit/look";

const NOTE_TEXT = "# Plan\n\nfirst point\n\n## Detail\n\n- item\n    - nested\n- other\n\n# Later\n\nthe end";

function harness(): Harness {
  const h = Harness.withNotes(120, 40, [["Folds", NOTE_TEXT]]);
  open(h, "Folds");
  return h;
}

const folds = (h: Harness): number => h.app.note?.editor.getFolds().length ?? -1;

test("the fold keys fold and unfold at the cursor and everywhere", () => {
  const h = harness();
  vim(h, "zc");
  expect(folds(h)).toBe(1);
  let s = screen(h);
  expect(s).toContain("\u25b8 # Plan \u2026");
  expect(s.includes("first point") || s.includes("Detail")).toBe(false);
  expect(s).toContain("Later");
  vim(h, "zo");
  expect(folds(h)).toBe(0);
  expect(screen(h)).toContain("first point");
  vim(h, "za");
  expect(folds(h)).toBe(1);
  vim(h, "za");
  expect(folds(h)).toBe(0);
  vim(h, "zM");
  expect(folds(h)).toBe(2);
  s = screen(h);
  expect(s.includes("Later \u2026") && !s.includes("the end")).toBe(true);
  vim(h, "zR");
  expect(folds(h)).toBe(0);
});

test("the gutter folds a list item and the ellipsis unfolds it", () => {
  const h = harness();
  const text = textArea(h);
  const [, y] = cellOf(h, "item");
  click(h, text.x - 2, y);
  expect(folds(h)).toBe(1);
  const s = screen(h);
  expect(s).not.toContain("nested");
  expect(s).toContain("other");
  const [x2, y2] = cellOf(h, "\u2026");
  click(h, x2, y2);
  expect(folds(h)).toBe(0);
  expect(screen(h)).toContain("nested");
});

test("j steps over a closed fold and a search into it opens it", () => {
  const h = harness();
  vim(h, "zc");
  vim(h, "j");
  expect(cursorLine(h)).toBe(9);
  expect(folds(h)).toBe(1);
  vim(h, "k");
  expect(cursorLine(h)).toBe(0);
  expect(folds(h)).toBe(1);
  vim(h, "/nested<CR>");
  expect(folds(h)).toBe(0);
  expect(cursorLine(h)).toBe(7);
});
