import { expect, test } from "bun:test";
import { noteAt } from "../../src/app/screens/list";
import { key, mouse, open, screen, setTimes, stored, titles, vim } from "../kit/drive";
import { Harness } from "../kit/harness";

const YESTERDAY = "2025-11-12T12:00:00.000Z";
const OLDER = "2025-09-29T12:00:00.000Z";
const selectedTitle = (h: Harness): string | undefined => noteAt(h.app, h.app.list.selected)?.title;

test("the list and the note scroll on their own", () => {
  const notes: [string, string][] = Array.from({ length: 80 }, (_, i) => [`note ${String(i + 1)}`, ""]);
  notes.push(["long", Array.from({ length: 200 }, (_, i) => `paragraph ${String(i + 1)}\n\n`).join("")]);
  const h = Harness.withNotes(120, 30, notes);
  const page = h.app.layout().page;
  for (let i = 0; i < 5; i++) {
    mouse(h, { t: "scrollDown" }, page.x + 5, 10);
  }
  expect(h.app.list.offset).toBe(15);
  expect(h.app.list.selected).toBe(0);
  open(h, "long");
  const note = h.app.layout().note;
  for (let i = 0; i < 5; i++) {
    mouse(h, { t: "scrollDown" }, note.x + 20, note.y + 10);
  }
  expect(h.app.note?.editor.scrollLine() ?? 0).toBeGreaterThan(0);
  const lines = screen(h).replace(/\n$/u, "").split("\n");
  expect(lines.length).toBe(30);
  expect((lines[28] ?? "").includes("NORMAL") && (lines[28] ?? "").includes("words")).toBe(true);
});

function dated(): Harness {
  const h = Harness.withNotes(120, 40, [["Fresh", "a"], ["Also fresh", "b"], ["From yesterday", "c"], ["Older", "d"], ["Projects/Nested old", "e"]]);
  setTimes(h, "Fresh", null, "2025-11-13T02:13:19.000Z");
  setTimes(h, "Also fresh", OLDER, "2025-11-13T02:00:00.000Z");
  setTimes(h, "From yesterday", YESTERDAY, YESTERDAY);
  setTimes(h, "Older", OLDER, "2025-09-29T12:00:01.000Z");
  setTimes(h, "Projects/Nested old", "2025-09-29T11:00:00.000Z", OLDER);
  return h;
}

test("the list is last modified first under date groups with times on the right", () => {
  const h = dated();
  expect(titles(h)).toEqual(["Fresh", "Also fresh", "From yesterday", "Older", "Projects/Nested old"]);
  const s = screen(h);
  const cases: [string, string][] = [["Fresh", "02:13"], ["Also fresh", "02:00"], ["From yesterday", "yesterday"], ["Older", "sep 29"], ["Projects/Nested old", "sep 29"]];
  for (const [title, time] of cases) {
    const line = s.split("\n").find((l) => l.includes(` ${title} `)) ?? "";
    expect(line.trimEnd().endsWith(time)).toBe(true);
  }
  const lines = s.split("\n").map((l) => l.trimEnd());
  const at = (needle: string): number => lines.findIndex((l) => l.includes(needle));
  expect(lines[at("today")]?.trim()).toBe("\uf0d7 today  2 notes");
  expect(lines[at("yesterday  ")]?.trim()).toBe("\uf0d7 yesterday  1 note");
  expect(lines[at("september")]?.trim()).toBe("\uf0d7 september  2 notes");
  expect(at("today") < at(" Fresh ") && at(" Also fresh ") < at("yesterday  ")).toBe(true);
  expect(at("yesterday  ") < at(" From yesterday ") && at(" From yesterday ") < at("september")).toBe(true);
  expect(at("september")).toBeLessThan(at(" Older "));
  for (const c of ["g", "g", "j", "j"]) {
    key(h, c);
  }
  expect(selectedTitle(h)).toBe("From yesterday");
  key(h, "k");
  expect(selectedTitle(h)).toBe("Also fresh");
  key(h, "s");
  expect(h.app.shell.popup).toBeNull();
});

test("the row the editor came back from stays put until the list is opened fresh", () => {
  const h = Harness.withNotes(120, 40, [["a", ""], ["b", ""], ["c", ""]]);
  expect(titles(h)).toEqual(["c", "b", "a"]);
  open(h, "b");
  vim(h, "iedited<Esc>Q");
  expect(stored(h, "b")).toBe("edited");
  expect(titles(h)).toEqual(["c", "b", "a"]);
  expect(selectedTitle(h)).toBe("b");
  setTimes(h, "a", null, "2099-01-01T00:00:00.000Z");
  expect(titles(h)).toEqual(["c", "b", "a"]);
  key(h, "tab");
  key(h, "tab");
  expect(titles(h)).toEqual(["a", "b", "c"]);
  expect(selectedTitle(h)).toBe("b");
});
