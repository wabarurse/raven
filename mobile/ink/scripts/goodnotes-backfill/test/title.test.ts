import { describe, expect, test } from "bun:test";
import { TITLE_SEPARATOR, folderPathOfTitle, notebookTitle } from "../src/title.ts";

type Row = { name: string; folders: string[]; file: string; title: string };

const rows: Row[] = [
  { name: "nested folders", folders: ["math117", "Problems Sets"], file: "Problem Set 8", title: "math117 / Problems Sets / Problem Set 8" },
  { name: "deepest folder", folders: ["math117", "Problems Sets", "Midterm"], file: "117 Problem Set 1", title: "math117 / Problems Sets / Midterm / 117 Problem Set 1" },
  { name: "no folder", folders: [], file: "polar", title: "polar" },
  { name: "empty segments are dropped", folders: ["math117", "", "  "], file: "FWEH", title: "math117 / FWEH" },
  { name: "spaces are trimmed and collapsed", folders: ["  math117 "], file: "Problem   Set  9 ", title: "math117 / Problem Set 9" },
  { name: "a slash inside a name cannot split the path", folders: ["a/b"], file: "c", title: "a-b / c" },
  { name: "decomposed accents become one form", folders: ["cafe\u0301"], file: "notes", title: "caf\u00e9 / notes" },
];

describe("notebookTitle", () => {
  test.each(rows)("$name", ({ folders, file, title }) => {
    expect(notebookTitle({ folders, name: file })).toBe(title);
  });

  test("the separator is the one thing a later folders feature splits on", () => {
    expect(TITLE_SEPARATOR).toBe(" / ");
    expect(folderPathOfTitle("math117 / Problems Sets / Problem Set 8")).toEqual(["math117", "Problems Sets"]);
    expect(folderPathOfTitle("polar")).toEqual([]);
  });
});
