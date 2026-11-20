import { expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { cellsFor, fittedPixels, kittyId } from "../../src/app/attach/encode";
import { fileOf, sourceKey } from "../../src/app/attach/graphics";
import { cleanPath, pastedPaths } from "../../src/app/attach/paths";
import { dataUri } from "../../src/core/dataUri";
import { paper, shrink } from "../../src/core/image/ink";
import { raster, resize, type Raster } from "../../src/core/image/raster";
import { complete } from "../../src/runtime/files/ops";
import { tidyPage } from "../../src/runtime/files/pdfText";
import type { Printer } from "../../src/runtime/printer";

type Rgb = [number, number, number];

function put(img: Raster, x: number, y: number, c: Rgb): void {
  if (x >= 0 && y >= 0 && x < img.width && y < img.height) {
    img.data.set([c[0], c[1], c[2], 255], (y * img.width + x) * 4);
  }
}

function writtenPage(paperC: Rgb, rule: Rgb, ink: Rgb): Raster {
  const page = raster(1224, 1584, [paperC[0], paperC[1], paperC[2], 255]);
  for (let y = 0; y < 1584; y += 40) {
    for (let x = 0; x < 1224; x++) {
      put(page, x, y, rule);
    }
  }
  for (let x = 120; x < 1100; x++) {
    const y = Math.trunc(300 + 30 * Math.sin(x / 40));
    for (let t = 0; t < 3; t++) {
      put(page, x, y + t, ink);
    }
  }
  for (let t = 0; t < 400; t++) {
    for (let d = 0; d < 2; d++) {
      put(page, 200 + t + d, 600 + t, ink);
    }
  }
  for (let a = 0; a < 2000; a++) {
    const angle = (a / 2000) * Math.PI * 2;
    const x = Math.trunc(800 + 150 * Math.cos(angle));
    const y = Math.trunc(900 + 150 * Math.sin(angle));
    put(page, x, y, ink);
    put(page, x + 1, y, ink);
  }
  return page;
}

function inked(img: Raster, ink: Rgb): number {
  let n = 0;
  for (let i = 0; i < img.data.length; i += 4) {
    const d = Math.max(Math.abs((img.data[i] ?? 0) - ink[0]), Math.abs((img.data[i + 1] ?? 0) - ink[1]), Math.abs((img.data[i + 2] ?? 0) - ink[2]));
    n += d < 48 ? 1 : 0;
  }
  return n;
}

test("thin strokes survive where averaging loses them", () => {
  const page = writtenPage([246, 244, 238], [226, 224, 220], [20, 20, 30]);
  const ours = shrink(page, 60, 78);
  expect(inked(resize(page, 60, 78), [20, 20, 30])).toBe(0);
  const kept = inked(ours, [20, 20, 30]);
  expect(kept).toBeGreaterThanOrEqual(60);
  let paperCount = 0;
  for (let i = 0; i < ours.data.length; i += 4) {
    paperCount += ours.data[i] === 246 && ours.data[i + 1] === 244 && ours.data[i + 2] === 238 ? 1 : 0;
  }
  expect(kept + paperCount).toBe(60 * 78);
});

test("light ink on dark paper too", () => {
  const page = writtenPage([0x2b, 0x2b, 0x2b], [0x36, 0x36, 0x36], [0xf3, 0xf3, 0xf3]);
  expect(paper(page)).toEqual([0x2b, 0x2b, 0x2b]);
  expect(inked(shrink(page, 60, 78), [0xf3, 0xf3, 0xf3])).toBeGreaterThanOrEqual(60);
});

test("a picture on the page keeps its colour", () => {
  const page = raster(400, 400, [250, 250, 250, 255]);
  for (let y = 100; y < 300; y++) {
    for (let x = 100; x < 300; x++) {
      put(page, x, y, [200, 40, 40]);
    }
  }
  const ours = shrink(page, 20, 20);
  expect([...ours.data.subarray((10 * 20 + 10) * 4, (10 * 20 + 10) * 4 + 3)]).toEqual([200, 40, 40]);
  expect([...ours.data.subarray((1 * 20 + 1) * 4, (1 * 20 + 1) * 4 + 3)]).toEqual([250, 250, 250]);
});

test("a picture is fitted to its box keeping its proportions", () => {
  expect(fittedPixels([600, 800], { cols: 30, rows: 20 }, [10, 20])).toEqual([300, 400]);
  expect(fittedPixels([600, 800], { cols: 60, rows: 10 }, [10, 20])).toEqual([150, 200]);
  expect(fittedPixels([300, 400], { cols: 60, rows: 0 }, [10, 20])).toEqual([600, 800]);
  expect(cellsFor([600, 800], [10, 20])).toEqual([60, 40]);
  expect(cellsFor([601, 801], [10, 20])).toEqual([61, 41]);
});

test("kitty ids differ and are never zero", () => {
  const a = kittyId();
  const b = kittyId();
  expect(a).not.toBe(b);
  expect(a !== 0 && b !== 0).toBe(true);
});

test("a dropped path loses its quotes, escapes and scheme", () => {
  expect(cleanPath("  /tmp/a.png \n")).toBe("/tmp/a.png");
  expect(cleanPath("'/tmp/my photo.png'")).toBe("/tmp/my photo.png");
  expect(cleanPath('"/tmp/my photo.png"')).toBe("/tmp/my photo.png");
  expect(cleanPath("/tmp/my\\ photo\\(1\\).png")).toBe("/tmp/my photo(1).png");
  expect(cleanPath("file:///tmp/my%20photo.png")).toBe("/tmp/my photo.png");
  expect(cleanPath("file://localhost/tmp/a.pdf")).toBe("/tmp/a.pdf");
  expect(cleanPath("C:\\tmp\\a.png")).toBe("C:\\tmp\\a.png");
});

test("a paste is paths only when every word is an attachable file", () => {
  expect(pastedPaths("/tmp/a.png")).toEqual(["/tmp/a.png"]);
  expect(pastedPaths("~/Pictures/cat.JPG\n")).toEqual(["~/Pictures/cat.JPG"]);
  expect(pastedPaths("'/tmp/my photo.png'")).toEqual(["/tmp/my photo.png"]);
  expect(pastedPaths("/tmp/a\\ b.png /tmp/c.pdf '/tmp/d e.mp4'")).toEqual(["/tmp/a b.png", "/tmp/c.pdf", "/tmp/d e.mp4"]);
  for (const no of ["see /tmp/a.png", "a.png", "/tmp/notes.txt", "/tmp/a.png and more", "line one\n/tmp/a.png", ""]) {
    expect(pastedPaths(no)).toBeNull();
  }
});

test("a source is keyed by its file whatever the server and the page", () => {
  const id = "3f2b8c1e-5a4d-4e6f-9a7b-1c2d3e4f5a6b";
  const key = sourceKey(`http://127.0.0.1:1/api/files/${id}/content#page=2`);
  expect(key).toBe(`file:${id}`);
  expect(fileOf(key)).toBe(id);
  expect(sourceKey("data:image/png;base64,AAAA")).toBe("data:image/png;base64,AAAA");
  expect(fileOf("data:image/png;base64,AAAA")).toBeNull();
});

test("a data address gives its type and bytes", () => {
  expect(dataUri("data:image/png;base64,aGk=")).toEqual(["image/png", new TextEncoder().encode("hi")]);
  expect(dataUri("data:text/plain,a%20b")).toEqual(["text/plain", new TextEncoder().encode("a b")]);
  expect(dataUri("http://x/y.png")).toBeNull();
});

test("a page of pdf text loses its blank runs", () => {
  expect(tidyPage("\n\n  Title  \n\n\n\nbody \n\n")).toBe("  Title\n\nbody");
});

test("completion takes the longest unambiguous step", () => {
  const dir = mkdtempSync(join(tmpdir(), "raven-complete-"));
  for (const name of ["report-a.pdf", "report-b.pdf", "cat.png", ".hidden.png"]) {
    writeFileSync(join(dir, name), "x");
  }
  mkdirSync(join(dir, "pictures"));
  const printer: Printer = { desktopBin: null, opener: { t: "none" }, home: dir, pathVar: null, cwd: dir };
  expect(complete(printer, "~/rep")).toEqual(["~/report-", ["report-a.pdf", "report-b.pdf"]]);
  expect(complete(printer, "~/c")[0]).toBe("~/cat.png");
  expect(complete(printer, "pic")[0]).toBe("pictures/");
  expect(complete(printer, "~/zzz")).toEqual(["~/zzz", []]);
  expect(complete(printer, "~/.h")[0]).toBe("~/.hidden.png");
  expect(complete(printer, "~/")[1].length).toBe(4);
});
