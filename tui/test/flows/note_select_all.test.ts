import { expect, test } from "bun:test";
import { advance, key, open, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { editorRows, modeName, selected } from "../kit/look";

test("select all stays inside the current note", () => {
  const body = "first\nSecond line\nFinal line";
  const h = Harness.withNotes(120, 40, [["untouched", "other text"], ["current", body]]);
  open(h, "current");
  vim(h, "ggVG");
  expect(modeName(h)).toBe("V-LINE");
  expect(h.app.note?.editor.selectedText()).toBe(body);
  vim(h, "y");
  expect(h.copied).toEqual([`${body}\n`]);
  vim(h, "Q");
  vim(h, "ggVGx");
  open(h, "current");
  expect(text(h)).toBe(body);
  vim(h, "ggVGc");
  typeText(h, "replaced");
  key(h, "esc");
  expect(text(h)).toBe("replaced");
  advance(h, 1000);
  expect(stored(h, "current")).toBe("replaced");
  expect(stored(h, "untouched")).toBe("other text");
  vim(h, "u");
  expect(text(h)).toBe(body);
});

test("select all in live preview shows the whole note as source", () => {
  const body = "# Title\n\n- [ ] task\n**bold**";
  const h = Harness.withNotes(120, 40, [["styled", body]]);
  open(h, "styled");
  vim(h, "ggVG");
  expect(selected(h)).toBe(body);
  expect(editorRows(h)).toEqual(["# Title", "\u2500", "", "- \u2610 task", "**bold**"]);
  vim(h, "cx<Esc>");
  expect(text(h)).toBe("x");
});
