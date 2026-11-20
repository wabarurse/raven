import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { ex, reload, screen, titles } from "../kit/drive";
import { groupByDate } from "../../../shared/notesEngine/src/dateGroups";
import { SORTS } from "../../src/app/screens/listState";
import { Harness, WALL_BASE } from "../kit/harness";

const NOTES: [string, string][] = [
  ["banana", ""],
  ["apple", ""],
  ["cherry", ""],
  ["Zebra", ""],
];

const desktopOrder = (h: Harness, sort: "updated" | "created" | "title"): string[] => {
  const sorted = [...h.app.notes]
    .sort((first, second) => Number(second.isBookmarked) - Number(first.isBookmarked) || (sort === "title" ? first.title.localeCompare(second.title) : sort === "updated" ? second.updatedAt.localeCompare(first.updatedAt) : second.createdAt.localeCompare(first.createdAt)))
  ;
  const flat = sort === "title" ? sorted : groupByDate(sorted, (n) => (sort === "created" ? n.createdAt : n.updatedAt), new Date(WALL_BASE + h.now)).flatMap((g) => g.items);
  return flat.map((n) => n.title);
};

test("the list sorts as desktop's sort menu does, keeps the choice, and groups by date only for a time sort", () => {
  const h = Harness.withNotes(120, 40, NOTES);
  const times: [string, string, string][] = [
    ["banana", "2025-11-01T12:00:00.000Z", "2025-11-09T12:00:00.000Z"],
    ["apple", "2025-11-03T12:00:00.000Z", "2025-11-04T12:00:00.000Z"],
    ["cherry", "2025-11-02T12:00:00.000Z", "2025-11-10T12:00:00.000Z"],
    ["Zebra", "2025-11-05T12:00:00.000Z", "2025-11-06T12:00:00.000Z"],
  ];
  for (const [title, created, updated] of times) {
    h.store.db.run("UPDATE notes SET created_at = ?1, updated_at = ?2, is_pinned = ?3 WHERE title = ?4", [created, updated, title === "apple" ? 1 : 0, title]);
  }
  reload(h);
  for (const sort of SORTS) {
    ex(h, `sort ${sort}`);
    expect(titles(h)).toEqual(desktopOrder(h, sort));
    expect(h.app.list.lines.some((l) => l.t === "group")).toBe(sort !== "title");
  }
  const state: unknown = JSON.parse(readFileSync(join(h.dir, "state.json"), "utf8"));
  expect(state).toMatchObject({ "twozero.notes.sort": "title" });
  const again = h.relaunch();
  expect(titles(again)).toEqual(desktopOrder(again, "title"));
  ex(again, "sort");
  expect(screen(again)).toContain("sorted by title");
  ex(again, "sort size");
  expect(screen(again)).toContain("sort by updated, created or title");
});
