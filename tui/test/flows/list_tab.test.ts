import { expect, test } from "bun:test";
import { NOTE } from "../../src/app/screens/ids";
import { advance, chord, key, newNote, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";

test("tab nests a bullet and shift-tab un-nests it", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "plain");
  key(h, "home");
  key(h, "tab");
  expect(text(h)).toBe("    plain");
  expect(h.app.focus).toBe(NOTE);
  vim(h, "<Esc>0DA");
  typeText(h, "- item");
  expect(text(h)).toBe("- item");
  key(h, "tab");
  expect(text(h)).toBe("    - item");
  expect(h.app.focus).toBe(NOTE);
  chord(h, "backTab", { shift: true });
  expect(text(h)).toBe("- item");
  key(h, "tab");
  key(h, "tab");
  expect(text(h)).toBe("        - item");
  chord(h, "backTab", { shift: true });
  expect(text(h)).toBe("    - item");
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe("    - item");
});
