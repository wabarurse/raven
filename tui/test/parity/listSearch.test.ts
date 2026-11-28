import { expect, test } from "bun:test";
import { buildNoteIndex, searchNotes } from "../../../shared/notesEngine/src/knowledge";
import { reload, screen, setTimes, titles, typeText } from "../kit/drive";
import { Harness } from "../kit/harness";

const NOTES: [string, string][] = [
  ["old garden plan", "garden beds and garden tools"],
  ["shopping", "buy a garden hose"],
  ["garden", "the title says it"],
  ["journal", "nothing here"],
];

test("a search on the list is ranked as desktop's search section ranks it, with no date groups", () => {
  const h = Harness.withNotes(120, 40, NOTES);
  setTimes(h, "old garden plan", null, "2025-01-01T00:00:00.000Z");
  setTimes(h, "garden", null, "2025-06-01T00:00:00.000Z");
  reload(h);
  const index = buildNoteIndex(h.app.notes.map((n) => ({ id: n.id, title: n.title, content: n.content })));
  const desktop = searchNotes(index, "garden")
    .sort((a, b) => b.score - a.score)
    .map((r) => r.note.title);
  typeText(h, "/garden");
  expect(titles(h)).toEqual(desktop);
  expect(screen(h)).not.toContain("today  ");
});
