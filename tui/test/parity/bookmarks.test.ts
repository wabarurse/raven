import { expect, test } from "bun:test";
import { ex, key, open, screen, titles } from "../kit/drive";
import { Harness } from "../kit/harness";

const flag = (h: Harness, title: string): boolean => h.app.notes.find((n) => n.title === title)?.isBookmarked ?? false;

test("b bookmarks a row and removes it again, as desktop's row menu; :bookmarks is desktop's bookmarks section", () => {
  const h = Harness.withNotes(120, 40, [["alpha", ""], ["beta", ""], ["gamma", ""]]);
  ex(h, "bookmarks");
  expect(screen(h)).toContain("[bookmarks]");
  expect(screen(h)).toContain("bookmark a note to see it here.");
  key(h, "q");
  expect(screen(h)).toContain("[notes]");
  key(h, "j");
  key(h, "b");
  expect(flag(h, "beta")).toBe(true);
  expect(titles(h)[0]).toBe("beta");
  expect(screen(h)).toContain("\u{f02e} beta");
  open(h, "alpha");
  ex(h, "bookmarks");
  expect(titles(h)).toEqual(["beta"]);
  expect(screen(h)).toContain("1 bookmark");
  expect(h.app.list.lines.some((l) => l.t === "group")).toBe(false);
  key(h, "b");
  expect(flag(h, "beta")).toBe(false);
  expect(titles(h)).toEqual([]);
  key(h, "esc");
  key(h, "q");
  expect(titles(h).length).toBe(3);
  expect(h.quit).toBe(false);
});
