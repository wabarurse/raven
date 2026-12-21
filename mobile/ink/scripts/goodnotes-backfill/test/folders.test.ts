import { describe, expect, test } from "bun:test";
import { buildFolderTree } from "../src/folders.ts";

describe("the folder tree", () => {
  test("every level of every notebook's path is a folder, parents before children, with direct counts", () => {
    const built = buildFolderTree(
      [["math117", "Problems Sets", "Midterm"], ["math117", "Problems Sets"], ["math117"], ["math117"], []],
      [],
    );
    expect(built.ok).toBe(true);
    if (!built.ok) return;
    expect(built.data.map((node) => [node.path.join(" / "), node.notebooks, node.parentKey])).toEqual([
      ["math117", 2, null],
      ["math117 / Problems Sets", 1, "math117"],
      ["math117 / Problems Sets / Midterm", 1, "math117/problems sets"],
    ]);
  });

  test("empty folders from the folder list are made too, and are not counted twice", () => {
    const built = buildFolderTree([["math117"]], [["math117"], ["math117", "Midterm", "Past Exams"]]);
    expect(built.ok && built.data.map((node) => [node.path.join(" / "), node.notebooks, node.fromMeta])).toEqual([
      ["math117", 1, false],
      ["math117 / Midterm", 0, true],
      ["math117 / Midterm / Past Exams", 0, true],
    ]);
  });

  test("two spellings of one folder are one folder", () => {
    const built = buildFolderTree([["Math117", "Midterm"], ["math117", "midterm"]], []);
    expect(built.ok && built.data.length).toBe(2);
    expect(built.ok && built.data[1]?.notebooks).toBe(2);
  });

  test("a name the server would refuse stops the run before anything is written", () => {
    const built = buildFolderTree([["x".repeat(201)]], []);
    expect(built.ok).toBe(false);
  });
});
