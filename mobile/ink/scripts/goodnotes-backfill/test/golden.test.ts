import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { convertFile } from "../src/convert.ts";

let work = "";

beforeEach(async () => {
  work = await mkdtemp(join(tmpdir(), "gb-golden-"));
});

afterEach(async () => {
  await rm(work, { recursive: true, force: true });
});

test("reads a package exactly as the swift converter writes it", async () => {
  const converted = await convertFile({
    converter: join(import.meta.dir, "fixtures", "copy-golden.sh"),
    file: "ignored.goodnotes",
    title: "Golden",
    workDirectory: work,
    strict: false,
    onOutput: () => undefined,
  });
  expect(converted.ok).toBe(true);
  if (!converted.ok) return;
  const book = converted.data;
  expect(book.notebookId).toBe("6c63ffac-2282-5c72-903b-0a3b71c5ac41");
  expect(book.pageCount).toBe(2);
  expect(book.coverTone).toBe("light");
  expect(book.stats).toEqual({ strokes: 3, pictures: 0, pdfPages: 2, pdfFiles: 1, leftOut: 0 });
  expect(book.pages.map((page) => page.id)).toEqual(["1942127b-093f-567a-8b98-104377911b2a", "99d17258-3ade-5a6c-bdc6-7baab152dca5"]);
  expect(book.assets.map((asset) => asset.hash)).toEqual(["f6517dd27d5ecc5a5b58303501f0822e51cbdcc99ed567f1107b5af7a4f79a30"]);
  expect(book.manifest.hash).toMatch(/^[0-9a-f]{64}$/);
  expect(book.bytes).toBe(book.manifest.bytes + book.pages.reduce((sum, page) => sum + page.bytes, 0) + book.assets.reduce((sum, asset) => sum + asset.bytes, 0));
});

test("a converter that exits non-zero is a failure with its own words", async () => {
  const converted = await convertFile({
    converter: "/usr/bin/false",
    file: "x.goodnotes",
    title: "x",
    workDirectory: work,
    strict: false,
    onOutput: () => undefined,
  });
  expect(converted).toEqual({ ok: false, error: "convert failed: " });
});
