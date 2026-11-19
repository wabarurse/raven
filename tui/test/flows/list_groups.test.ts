import { expect, test } from "bun:test";
import { isHeader, noteAt, restoreFolds } from "../../src/app/screens/list";
import { click, key, open, reload, screen, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf } from "../kit/look";

const CARET_OPEN = "\u{f0d7}";
const CARET_FOLDED = "\u{f0da}";

const setTime = (h: Harness, title: string, iso: string, bookmarked: boolean): void => {
  h.store.db.run("UPDATE notes SET updated_at = ?1, is_pinned = ?2 WHERE title = ?3", [iso, bookmarked ? 1 : 0, title]);
};

const headers = (h: Harness): string[] => h.app.list.lines.flatMap((l) => (l.t === "group" ? [`${l.label} ${l.count}`] : []));
const rows = (h: Harness): string[] => h.app.list.rows.map((_, row) => noteAt(h.app, row)?.title ?? "<header>");

const ownersList = (): Harness => {
  const h = Harness.withNotes(100, 30, [
    ["orca harness", ""],
    ["agent notes attributes", ""],
    ["securing my digital life", ""],
    ["raven", ""],
    ["shopping list", ""],
    ["lily pad walk ideas", ""],
  ]);
  h.app.shell.clock.zone = () => -5 * 3600 * 1000;
  setTime(h, "orca harness", "2025-11-03T16:53:23.655Z", false);
  setTime(h, "agent notes attributes", "2025-11-04T21:16:17.727Z", false);
  setTime(h, "securing my digital life", "2025-11-12T02:53:21.781Z", false);
  setTime(h, "raven", "2025-11-12T00:22:35.691Z", false);
  setTime(h, "shopping list", "2025-11-11T03:58:24.668Z", false);
  setTime(h, "lily pad walk ideas", "2025-11-10T00:04:14.736Z", true);
  reload(h);
  return h;
};

test("each group comes once, newest first, even when the list is held", () => {
  const h = ownersList();
  open(h, "securing my digital life");
  vim(h, "Q");
  setTime(h, "agent notes attributes", "2025-11-12T17:52:39.724Z", false);
  setTime(h, "orca harness", "2025-11-13T01:00:17.517Z", false);
  reload(h);
  expect(headers(h)).toEqual(["today 2", "yesterday 2", "this week 1", "last week 1"]);
  const titles = rows(h);
  const at = (t: string): number => titles.indexOf(t);
  expect(at("orca harness")).toBeLessThan(at("securing my digital life"));
  expect(at("agent notes attributes")).toBeLessThan(at("raven"));
  expect(at("raven") < at("shopping list") && at("shopping list") < at("lily pad walk ideas")).toBe(true);
  const s = screen(h);
  for (const label of ["today", "yesterday"]) {
    expect(s.split(`${CARET_OPEN} ${label}  `).length - 1).toBe(1);
  }
});

test("a bookmark leads its group and local midnight decides the day", () => {
  const h = ownersList();
  setTime(h, "raven", "2025-11-12T04:59:00.000Z", true);
  setTime(h, "securing my digital life", "2025-11-12T05:01:00.000Z", false);
  reload(h);
  const titles = rows(h);
  expect(headers(h)[0]).toBe("today 1");
  expect(titles[0]).toBe("securing my digital life");
  expect(headers(h)[1]).toBe("yesterday 1");
  expect(titles[1]).toBe("raven");
});

test("groups fold by key, by enter and by click, and the list skips their rows", () => {
  const h = ownersList();
  key(h, "g");
  key(h, "g");
  const first = h.app.list.lines.find((l) => l.t === "group");
  const header = first !== undefined && first.t === "group" ? first.label : "";
  vim(h, "za");
  expect(screen(h)).toContain(`${CARET_FOLDED} ${header}  `);
  expect(isHeader(h.app, h.app.list.selected)).toBe(true);
  const last = h.settings.at(-1);
  expect(last?.[0]).toBe("twozero.tui.listFolds");
  expect(Array.isArray(last?.[1]) && last[1].length === 1).toBe(true);
  vim(h, "j");
  expect(noteAt(h.app, h.app.list.selected)).not.toBeNull();
  vim(h, "k");
  expect(isHeader(h.app, h.app.list.selected)).toBe(true);
  key(h, "enter");
  expect(screen(h)).toContain(`${CARET_OPEN} ${header}  `);
  expect(h.app.list.folded.size).toBe(0);
  vim(h, "zc");
  expect(h.app.list.folded.size).toBe(1);
  vim(h, "zo");
  expect(h.app.list.folded.size).toBe(0);
  vim(h, "zM");
  const groups = headers(h).length;
  expect(h.app.list.folded.size).toBe(groups);
  expect(h.app.list.rows.length).toBe(groups);
  key(h, "/");
  typeText(h, "raven");
  expect(rows(h)).toContain("raven");
  key(h, "esc");
  key(h, "esc");
  expect(h.app.list.rows.length).toBe(groups);
  vim(h, "zR");
  expect(h.app.list.folded.size).toBe(0);
  let [x, y] = cellOf(h, "yesterday  ");
  click(h, x, y);
  expect(screen(h)).toContain(`${CARET_FOLDED} yesterday  `);
  [x, y] = cellOf(h, "yesterday  ");
  click(h, x, y);
  expect(screen(h)).toContain(`${CARET_OPEN} yesterday  `);
});

test("folds come back from state json", () => {
  const h = ownersList();
  restoreFolds(h.app, ["yesterday"]);
  expect(screen(h)).toContain(`${CARET_FOLDED} yesterday  2 notes`);
  expect(rows(h)).not.toContain("raven");
});
