import { expect, test } from "bun:test";
import { pixel, type Raster } from "../../src/core/image/raster";
import { BAR, PAGE, pdf, SQUARE_Y, squareX } from "../../src/pages/fixture";
import { chain, openPdf } from "../../src/pages/index";
import { coreGraphics } from "../../src/pages/coregraphics";
import { quickLookRenderer } from "../../src/pages/quicklook";

type Px = [number, number, number, number];
const dark = (p: Px): boolean => p[0] < 60 && p[1] < 60 && p[2] < 60;
const white = (p: Px): boolean => p[0] > 230 && p[1] > 230 && p[2] > 230;
const red = (p: Px): boolean => p[0] > 200 && p[1] < 60 && p[2] < 60;

function check(page: Raster, n: number, width: number): void {
  const s = width / PAGE[0];
  const at = (x: number, y: number): Px => pixel(page, Math.trunc(x * s), Math.trunc(y * s));
  expect(page.width).toBe(width);
  expect(page.height).toBe(Math.round(PAGE[1] * s));
  const [top, bottom] = SQUARE_Y;
  const middle = Math.floor((top + bottom) / 2);
  const x = squareX(n);
  expect(dark(at(x + 30, middle))).toBe(true);
  expect(dark(at(x + 5, top + 5)) && dark(at(x + 55, bottom - 5))).toBe(true);
  expect(white(at(x + 30, top - 10)) && white(at(x + 30, bottom + 10))).toBe(true);
  for (let other = 1; other <= 4; other++) {
    if (squareX(other) !== x) {
      expect(white(at(squareX(other) + 30, middle))).toBe(true);
    }
  }
  const [bx0, bx1, by0, by1] = BAR;
  expect(red(at(Math.floor((bx0 + bx1) / 2), Math.floor((by0 + by1) / 2)))).toBe(true);
  expect(white(at(5, 5)) && white(at(295, 395))).toBe(true);
  let opaque = true;
  for (let i = 3; i < page.data.length; i += 4) {
    opaque = opaque && page.data[i] === 255;
  }
  expect(opaque).toBe(true);
}

test("every page renders with its ink where it belongs", () => {
  const file = pdf(5);
  const tried: string[] = [];
  for (const r of chain(null).filter((r) => r.name !== "qlmanage")) {
    const opened = r.open(file);
    if (!opened.ok) {
      continue;
    }
    const doc = opened.data;
    tried.push(r.name);
    expect(doc.pages()).toBe(5);
    expect(doc.pageSize(2)).toEqual([300, 400]);
    for (let n = 1; n <= 5; n++) {
      const page = doc.render(n, 300);
      expect(page.ok).toBe(true);
      if (page.ok) {
        check(page.data, n, 300);
      }
    }
    for (const w of [600, 1200]) {
      const page = doc.render(3, w);
      if (page.ok) {
        check(page.data, 3, w);
      }
      expect(page.ok).toBe(true);
    }
    expect(doc.render(6, 300).ok).toBe(false);
    doc.close();
  }
  if (process.platform === "darwin") {
    expect(tried).toContain("coregraphics");
  }
  expect(tried.length).toBeGreaterThan(0);
});

test("the chain takes the first renderer that opens the file", () => {
  const opened = openPdf(chain(null), pdf(2));
  expect(opened.ok).toBe(true);
  if (opened.ok) {
    if (process.platform === "darwin") {
      expect(opened.data[0]).toBe("coregraphics");
    }
    expect(opened.data[1].pages()).toBe(2);
  }
  expect(openPdf(chain("none"), pdf(1)).ok).toBe(false);
  expect(openPdf(chain("coregraphics"), new TextEncoder().encode("not a pdf at all")).ok).toBe(false);
});

test.if(process.platform === "darwin")("a page renders within the budget", () => {
  const opened = coreGraphics.open(pdf(4));
  expect(opened.ok).toBe(true);
  if (!opened.ok) {
    return;
  }
  const started = performance.now();
  for (let n = 1; n <= 4; n++) {
    expect(opened.data.render(n, 1200).ok).toBe(true);
  }
  expect((performance.now() - started) / 4).toBeLessThan(120);
});

test.if(process.platform === "darwin")("quick look renders page one only", () => {
  const opened = quickLookRenderer().open(pdf(3));
  expect(opened.ok).toBe(true);
  if (!opened.ok) {
    return;
  }
  const page = opened.data.render(1, 300);
  expect(page.ok).toBe(true);
  if (page.ok) {
    const s = page.data.height / PAGE[1];
    expect(dark(pixel(page.data, Math.trunc((squareX(1) + 30) * s), Math.trunc(70 * s)))).toBe(true);
  }
  expect(opened.data.render(2, 300).ok).toBe(false);
});
