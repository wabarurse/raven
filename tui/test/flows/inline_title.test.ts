import { expect, test } from "bun:test";
import { TITLE } from "../../src/app/screens/ids";
import { click, ex, key, newNote, open, screen, stored, text, titles, typeText, vim } from "../kit/drive";
import { append } from "../kit/files";
import { Harness } from "../kit/harness";
import { cellIn } from "../kit/hnotes";
import { cellOf, modeName } from "../kit/look";

const renames = (h: Harness): [string, string][] => h.sent.flatMap((r): [string, string][] => (r.t === "rename" ? [[r.id, r.title]] : []));
const sortedTitles = (h: Harness): string[] => [...titles(h)].sort();

test("the title is edited above the text and enter renames the note", () => {
  const h = Harness.withNotes(100, 30);
  newNote(h);
  typeText(h, "body");
  ex(h, "rename");
  expect(h.app.focus).toBe(TITLE);
  typeText(h, "Source note");
  expect(screen(h)).toContain("Source note");
  expect(renames(h)).toEqual([]);
  key(h, "enter");
  expect(titles(h)).toEqual(["Source note"]);
  expect(stored(h, "Source note")).toBe("body");
  expect(modeName(h)).toBe("NORMAL");
  vim(h, "A!<Esc>");
  expect(text(h)).toBe("body!");
  ex(h, "rename");
  key(h, "enter");
  expect(renames(h).length).toBe(1);
});

test("rename and a click reach the title and escape keeps the old one", () => {
  const h = Harness.withNotes(100, 30, [["Alpha", "one\ntwo"]]);
  open(h, "Alpha");
  vim(h, "jkk");
  expect(h.app.focus).not.toBe(TITLE);
  ex(h, "rename");
  expect(h.app.focus).toBe(TITLE);
  typeText(h, "Beta");
  key(h, "esc");
  expect(titles(h)).toEqual(["Alpha"]);
  expect(renames(h)).toEqual([]);
  const [x, y] = cellIn(h, h.app.layout().note, "Alpha");
  click(h, x + 2, y);
  expect(h.app.focus).toBe(TITLE);
  typeText(h, "-");
  key(h, "home");
  key(h, "delete");
  key(h, "end");
  key(h, "backspace");
  typeText(h, "A");
  key(h, "down");
  expect(titles(h)).toEqual(["l-phA"]);
});

test("a click into the text or another note renames as blur does", () => {
  const h = Harness.withNotes(100, 30, [["Alpha", "one"], ["Other", "two"]]);
  open(h, "Alpha");
  ex(h, "rename");
  typeText(h, "First");
  const [x, y] = cellOf(h, "one");
  click(h, x, y);
  expect(sortedTitles(h)).toEqual(["First", "Other"]);
  ex(h, "rename");
  typeText(h, "Second");
  open(h, "Other");
  expect(sortedTitles(h)).toEqual(["Other", "Second"]);
  expect(h.app.note?.title).toBe("Other");
});

test("an empty title gets the next default one", () => {
  const h = Harness.withNotes(100, 30, [["Alpha", "one"]]);
  open(h, "Alpha");
  ex(h, "rename");
  key(h, "backspace");
  expect(screen(h)).toContain("note title");
  key(h, "enter");
  expect(titles(h)).toEqual(["new note (1)"]);
});

test("a rename rewrites the links to the note and nothing else", () => {
  const linker = "see [[Plan]] and [[plan|the plan]] and [[Plan#Goals]] and ![[Plan]]\nnot [[Planning]] nor [[Plan B]] nor `[[Plan]]`";
  const h = Harness.withNotes(110, 30, [
    ["Plan", "# Goals\n\nself [[Plan#Goals]] and [[#Goals]]"],
    ["Linker", linker],
    ["Planning", "[[Plan B]]"],
    ["Plan B", "nothing"],
  ]);
  open(h, "Plan");
  append(h);
  typeText(h, " [[Plan]]");
  ex(h, "rename");
  typeText(h, "Roadmap");
  key(h, "enter");
  expect(sortedTitles(h)).toEqual(["Linker", "Plan B", "Planning", "Roadmap"]);
  expect(stored(h, "Linker")).toBe(
    "see [[Roadmap]] and [[Roadmap|the plan]] and [[Roadmap#Goals]] and ![[Roadmap]]\nnot [[Planning]] nor [[Plan B]] nor `[[Plan]]`",
  );
  expect(stored(h, "Roadmap")).toBe("# Goals\n\nself [[Roadmap#Goals]] and [[#Goals]] [[Roadmap]]");
  expect(stored(h, "Planning")).toBe("[[Plan B]]");
  expect(stored(h, "Plan B")).toBe("nothing");
  expect(h.app.note?.title).toBe("Roadmap");
  expect(text(h)).toBe("# Goals\n\nself [[Roadmap#Goals]] and [[#Goals]] [[Roadmap]]");
  expect(renames(h).length).toBe(1);
});
