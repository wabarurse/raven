import { expect, test } from "bun:test";
import { advance, click, ctrl, ex, newNote, open, screen, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { caret, cellOf, count, editorRows } from "../kit/look";

test("ctrl-l creates a checkbox that toggles on click", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "buy milk");
  ctrl(h, "l");
  expect(screen(h)).toContain("buy milk");
  expect([count(h, "\u2610"), count(h, "\u2611")]).toEqual([1, 0]);
  expect(editorRows(h)).toEqual(["- \u2610 buy milk"]);
  expect(text(h)).toBe("- [ ] buy milk");
  const before = caret(h);
  const [x, y] = cellOf(h, "\u2610");
  click(h, x, y);
  expect([count(h, "\u2611"), count(h, "\u2610")]).toEqual([1, 0]);
  expect(caret(h)).toBe(before);
  const [x2, y2] = cellOf(h, "\u2611");
  click(h, x2, y2);
  expect([count(h, "\u2611"), count(h, "\u2610")]).toEqual([0, 1]);
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe("- [ ] buy milk");
  const [x3, y3] = cellOf(h, "milk");
  click(h, x3, y3);
  ctrl(h, "l");
  expect(count(h, "\u2611")).toBe(1);
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe("- [x] buy milk");
});

test("the box is drawn and clickable and ctrl-l ticks it", () => {
  const h = Harness.withNotes(100, 30, [["list", "- [ ] one\n- [x] two\n    - [ ] three\ntail"]]);
  open(h, "list");
  expect(editorRows(h)).toEqual(["- \u2610 one", "\u2611 two", "    \u2610 three", "tail"]);
  const tick = (needle: string): void => {
    const [x, y] = cellOf(h, needle);
    click(h, x, y);
  };
  tick("\u2611");
  expect(text(h)).toBe("- [ ] one\n- [ ] two\n    - [ ] three\ntail");
  tick("\u2610 three");
  expect(text(h)).toBe("- [ ] one\n- [ ] two\n    - [x] three\ntail");
  vim(h, "gg");
  tick("\u2610 one");
  expect(text(h)).toBe("- [x] one\n- [ ] two\n    - [x] three\ntail");
  ctrl(h, "l");
  expect(text(h)).toBe("- [ ] one\n- [ ] two\n    - [x] three\ntail");
  ex(h, "set raw");
  expect(count(h, "\u2610") + count(h, "\u2611")).toBe(0);
  expect(screen(h).includes("- [ ] one") && screen(h).includes("- [x] three")).toBe(true);
});

test("the shortcut on several lines adds boxes then checks them all", () => {
  const h = Harness.withNotes(100, 30);
  newNote(h);
  typeText(h, "one\n- two\n[ ] three");
  vim(h, "<Esc>ggVG<C-l>");
  expect(text(h)).toBe("- [ ] one\n- [ ] two\n- [ ] three");
  vim(h, "gv<C-l>");
  expect(text(h)).toBe("- [x] one\n- [x] two\n- [x] three");
  vim(h, "gv<C-l>");
  expect(text(h)).toBe("- [ ] one\n- [ ] two\n- [ ] three");
  vim(h, "u");
  expect(text(h)).toBe("- [x] one\n- [x] two\n- [x] three");
});
