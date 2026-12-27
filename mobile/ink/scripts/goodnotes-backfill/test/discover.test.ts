import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { discover } from "../src/discover.ts";

let root = "";

const touch = async (path: string, text = "x"): Promise<void> => {
  await mkdir(join(path, ".."), { recursive: true });
  await writeFile(path, text);
};

const meta = JSON.stringify({ compatibilityVersion: 1, items: [{ path: "math117" }, { path: "math117/Midterm" }] });

beforeEach(async () => {
  root = await mkdtemp(join(tmpdir(), "gb-discover-"));
});

afterEach(async () => {
  await rm(root, { recursive: true, force: true });
});

describe("discover", () => {
  test("folders start at the folder that holds .goodnotesmeta, and subfolders are recursed", async () => {
    await touch(join(root, "export", ".goodnotesmeta"), meta);
    await touch(join(root, "export", "math117", "polar.goodnotes"));
    await touch(join(root, "export", "math117", "Problems Sets", "Midterm", "117 Problem Set 1.goodnotes"));
    await touch(join(root, "export", "math117", "Midterm", "Past Exams", "2019 blank.GOODNOTES"));
    await touch(join(root, "export", "math117", "readme.txt"));
    await touch(join(root, "export", "math117", ".hidden.goodnotes"));
    const found = await discover(join(root, "export"));
    expect(found.ok).toBe(true);
    if (!found.ok) return;
    expect(found.data.sources.map((source) => [source.folders.join(" / "), source.title])).toEqual([
      ["math117 / Midterm / Past Exams", "2019 blank"],
      ["math117", "polar"],
      ["math117 / Problems Sets / Midterm", "117 Problem Set 1"],
    ]);
    expect(found.data.metaFolders).toEqual([["math117"], ["math117", "Midterm"]]);
  });

  test("a subfolder of an export still gets the export's root as its first folder, and only its own listed folders", async () => {
    await touch(join(root, "export", ".goodnotesmeta"), meta);
    await touch(join(root, "export", "math117", "Midterm", "prep.goodnotes"));
    const found = await discover(join(root, "export", "math117", "Midterm"));
    expect(found.ok && found.data.sources.map((source) => [source.folders, source.title])).toEqual([[["math117", "Midterm"], "prep"]]);
    expect(found.ok && found.data.metaFolders).toEqual([["math117"], ["math117", "Midterm"]]);
  });

  test("without a folder list the folders start at the folder you gave", async () => {
    await touch(join(root, "math117", "Problems Sets", "Problem Set 8.goodnotes"));
    const found = await discover(join(root, "math117"));
    expect(found.ok && found.data.sources.map((source) => [source.folders, source.title])).toEqual([[["math117", "Problems Sets"], "Problem Set 8"]]);
  });

  test("one file has a title and no folder", async () => {
    await touch(join(root, "a", "Solo.goodnotes"));
    const found = await discover(join(root, "a", "Solo.goodnotes"));
    expect(found.ok && found.data.sources.map((source) => [source.folders, source.title])).toEqual([[[], "Solo"]]);
  });

  test("a folder list that is not one is an error, a missing path too", async () => {
    await touch(join(root, "bad", ".goodnotesmeta"), "{}");
    const bad = await discover(join(root, "bad"));
    expect(bad.ok).toBe(false);
    const missing = await discover(join(root, "nope"));
    expect(missing.ok).toBe(false);
  });
});
