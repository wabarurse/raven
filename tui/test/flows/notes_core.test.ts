import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { advance, chord, event, ex, key, newNote, open, paste, screen, stored, text, titles, typeText, vim } from "../kit/drive";
import { append } from "../kit/files";
import { Harness } from "../kit/harness";

const saves = (h: Harness): string[] => h.sent.flatMap((r) => (r.t === "save" ? [r.content] : []));

test("create, type, quit, relaunch and the text is there", () => {
  const h = Harness.withNotes(120, 40);
  expect(screen(h)).toContain("no notes yet");
  newNote(h);
  expect(titles(h)).toEqual(["new note (1)"]);
  typeText(h, "Kept across a relaunch.\nSecond line.");
  ex(h, "qa");
  expect(h.quit).toBe(true);
  expect(saves(h)).toEqual(["Kept across a relaunch.\nSecond line."]);
  const again = h.relaunch();
  expect(titles(again)).toEqual(["new note (1)"]);
  key(again, "enter");
  expect(text(again)).toBe("Kept across a relaunch.\nSecond line.");
  const s = screen(again);
  expect(s).toContain("Kept across a relaunch.");
  expect(s).toContain("live preview  6 words");
});

test("autosave waits for a pause in typing", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "a");
  advance(h, AUTOSAVE_MS - 1);
  expect(saves(h)).toEqual([]);
  typeText(h, "b");
  advance(h, AUTOSAVE_MS - 1);
  expect(saves(h)).toEqual([]);
  advance(h, 1);
  expect(saves(h)).toEqual(["ab"]);
  expect(stored(h, "new note (1)")).toBe("ab");
  advance(h, 10 * AUTOSAVE_MS);
  expect(saves(h)).toEqual(["ab"]);
  expect(h.app.nextDeadline()).toBeNull();
});

test("moving the cursor does not save", () => {
  const h = Harness.withNotes(120, 40, [["a", "one\ntwo"]]);
  open(h, "a");
  key(h, "down");
  chord(h, "end", { shift: true });
  advance(h, 10 * AUTOSAVE_MS);
  expect(saves(h)).toEqual([]);
});

test("opening another note saves the one being left", () => {
  const h = Harness.withNotes(120, 40, [["first", "1"], ["second", "2"]]);
  open(h, "first");
  append(h);
  typeText(h, " more");
  open(h, "second");
  expect(saves(h)).toEqual(["1 more"]);
  expect(text(h)).toBe("2");
  vim(h, "ix<Esc>");
  newNote(h);
  expect(saves(h)).toEqual(["1 more", "x2"]);
  expect(stored(h, "second")).toBe("x2");
});

test("a failed save is shown and tried again on quit", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "kept");
  const id = h.app.note?.id ?? "";
  const commands = h.app.update({ t: "tick" }, AUTOSAVE_MS);
  const kinds = commands.map((c) => (c.t === "store" ? c.request.t : c.t));
  expect(kinds).toEqual(["save", "saveUndo"]);
  const first = commands[0];
  const seq = first !== undefined && first.t === "store" && first.request.t === "save" ? first.request.seq : -1;
  event(h, { t: "store", event: { t: "saveFailed", id, seq, error: "disk full" } });
  expect(screen(h)).toContain("could not save: disk full");
  expect(h.app.note?.isUnsaved()).toBe(true);
  ex(h, "qa");
  expect(saves(h)).toEqual(["kept"]);
  expect(stored(h, "new note (1)")).toBe("kept");
});

test("undo and redo", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  vim(h, "one<Esc>");
  vim(h, "a two<Esc>");
  expect(text(h)).toBe("one two");
  vim(h, "u");
  expect(text(h)).toBe("one");
  vim(h, "<C-r>");
  expect(text(h)).toBe("one two");
  vim(h, "uu");
  expect(text(h)).toBe("");
  vim(h, "u");
  expect(text(h)).toBe("");
});

test("yank, delete and put go through the system clipboard", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  vim(h, "alpha beta<Esc>");
  vim(h, "yiw");
  expect(h.copied).toEqual(["beta"]);
  vim(h, "diw");
  expect(h.copied).toEqual(["beta", "beta"]);
  expect(text(h)).toBe("alpha ");
  h.clipboard = "gamma\r\ndelta";
  event(h, { t: "focusGained" });
  vim(h, "$p");
  expect(text(h)).toBe("alpha gamma\ndelta");
  vim(h, "G$");
  paste(h, " (pasted [text])");
  expect(text(h)).toBe("alpha gamma\ndelta (pasted [text])");
  vim(h, "u");
  expect(text(h)).toBe("alpha gamma\ndelta");
});

test("text typed at the list does not reach the note", () => {
  const h = Harness.withNotes(120, 40, [["a", "body"]]);
  open(h, "a");
  vim(h, "Q");
  typeText(h, "xyz");
  paste(h, "pasted");
  key(h, "enter");
  expect(text(h)).toBe("body");
  advance(h, 10 * AUTOSAVE_MS);
  expect(saves(h)).toEqual([]);
});
