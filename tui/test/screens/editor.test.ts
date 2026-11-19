import { test } from "bun:test";
import { event, ex, newNote, open, typeText, vim } from "../kit/drive";
import { NOTES } from "./notes";
import { snapshotAtBothSizes } from "./snap";

const LINKED: [string, string][] = [
  ["budget", "| item | q3 | q4 |\n| --- | --- | --- |\n| hosting | 40 | 55 |\n\ntotal: "],
  ["hosting costs", "rent the box"],
  ["hosting (old)", "the old box"],
];

test("normal mode", () => snapshotAtBothSizes("editor_normal", NOTES, (h) => (open(h, "groceries"), vim(h, "jw"))));
test("insert mode with the link completion", () => snapshotAtBothSizes("editor_insert_completion", LINKED, (h) => (open(h, "budget"), vim(h, "GA[[hos"))));
test("visual mode", () => snapshotAtBothSizes("editor_visual", NOTES, (h) => (open(h, "reading list"), vim(h, "jjwvee"))));
test("the command line", () => snapshotAtBothSizes("editor_command", NOTES, (h) => (open(h, "reading list"), vim(h, ":export ~/Desktop/meeting.pdf"))));
test("a note in live preview with wrapped lines", () => snapshotAtBothSizes("note_wrapped", NOTES, (h) => open(h, "reading list")));
test("the same note in source mode", () => snapshotAtBothSizes("note_source", NOTES, (h) => (open(h, "reading list"), ex(h, "set raw"))));
test("a selection across wide characters", () => snapshotAtBothSizes("note_selection", NOTES, (h) => (open(h, "groceries"), vim(h, "G$v2k"))));
test("a new note", () => snapshotAtBothSizes("note_new", NOTES, (h) => newNote(h)));
test("the share settings of a private note", () => snapshotAtBothSizes("note_share", NOTES, (h) => (open(h, "reading list"), vim(h, "S"))));
test("three heading levels without sized text", () => snapshotAtBothSizes("note_heading_levels", [["levels", "# One\n## Two\n### Three\nbody"]], (h) => (open(h, "levels"), vim(h, "G"))));
test("counts follow the text", () => snapshotAtBothSizes("status_counts", [], (h) => (newNote(h), typeText(h, "three short words\nand 四 more"))));
test("a failed save is said on the left", () =>
  snapshotAtBothSizes("status_save_failed", [], (h) => {
    newNote(h);
    typeText(h, "kept");
    const id = h.app.note === null ? "" : h.app.note.id;
    event(h, { t: "store", event: { t: "saveFailed", id, seq: 0, error: "disk full" } });
  }));
