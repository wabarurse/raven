import { expect, test } from "bun:test";
import { chord, open, screen, text, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { modeName } from "../kit/look";

test("cmd-c copies the visual area and says copied", () => {
  const h = Harness.withNotes(80, 24, [["note", "hello wide world"]]);
  open(h, "note");
  vim(h, "<Esc>0w");
  chord(h, "c", { super: true });
  expect(screen(h)).toContain("select text first");
  vim(h, "ve");
  expect(modeName(h)).toBe("VISUAL");
  chord(h, "c", { super: true });
  expect(h.copied[h.copied.length - 1]).toBe("wide");
  expect(screen(h)).toContain("copied");
  expect(text(h)).toBe("hello wide world");
  vim(h, "x");
  expect(screen(h)).not.toContain("copied");
  vim(h, "yy");
  expect(screen(h)).toContain("copied");
});
