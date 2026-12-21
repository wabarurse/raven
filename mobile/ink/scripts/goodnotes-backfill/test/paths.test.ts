import { describe, expect, test } from "bun:test";
import { folderId, folderKey, folderNameProblem, folderSegments, normalizeSegment, notebookTitle, uuidV5 } from "../src/paths.ts";

type Row = { name: string; input: string; expected: string };

const segments: Row[] = [
  { name: "plain", input: "Problem Set 8", expected: "Problem Set 8" },
  { name: "spaces are trimmed and collapsed", input: "  Problem   Set  9 ", expected: "Problem Set 9" },
  { name: "a slash inside a name cannot split a path", input: "a/b", expected: "a-b" },
  { name: "decomposed accents become one form", input: "cafe\u0301", expected: "caf\u00e9" },
];

describe("the path rule", () => {
  test.each(segments)("a name or folder segment: $name", ({ input, expected }) => {
    expect(normalizeSegment(input)).toBe(expected);
    expect(notebookTitle(input)).toBe(expected);
  });

  test("empty folder segments are dropped", () => {
    expect(folderSegments(["math117", "", "  ", "Midterm"])).toEqual(["math117", "Midterm"]);
  });

  test("a folder is the same folder whatever the case or spacing", () => {
    expect(folderKey(["math117", "Problems  Sets"])).toBe("math117/problems sets");
    expect(folderId(["math117", "Problems Sets"])).toBe(folderId(["MATH117", " problems sets "]));
    expect(folderId(["math117", "Midterm"])).not.toBe(folderId(["math117", "Midterm", "Past Exams"]));
    expect(folderId(["math117"])).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  });

  test("uuid v5 matches the reference vector", () => {
    expect(uuidV5("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "www.example.com")).toBe("2ed6657d-e927-568b-95e1-2665a8aea6a2");
  });

  test("the server's folder name rules", () => {
    expect(folderNameProblem("Midterm")).toBeNull();
    expect(folderNameProblem("")).not.toBeNull();
    expect(folderNameProblem("x".repeat(201))).not.toBeNull();
    expect(folderNameProblem("a\u0007b")).not.toBeNull();
  });
});
