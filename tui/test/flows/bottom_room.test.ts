import { expect, test } from "bun:test";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { SCROLLOFF } from "../../src/app/vim/state";
import { mouse, open, screen, vim } from "../kit/drive";
import { coloured } from "../kit/files";
import { Harness } from "../kit/harness";
import { cursorCell, editorRows, textArea } from "../kit/look";

const longNote = (): string => Array.from({ length: 200 }, (_, i) => `line ${i + 1}`).join("\n");
const so = SCROLLOFF;

const cursorRow = (h: Harness): [number, number] => {
  const t = textArea(h);
  return [cursorCell(h)[1] - t.y, t.height];
};

const rowOf = (h: Harness, text: string): number => editorRows(h).indexOf(text);

const topLine = (h: Harness): number => {
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  return open.editor.visibleLines()[0];
};

test("typing on the last line keeps scrolloff rows under the cursor", () => {
  const h = Harness.withNotes(80, 24, [["long", longNote()]]);
  open(h, "long");
  vim(h, "G");
  let [row, height] = cursorRow(h);
  expect(height - 1 - row).toBe(so);
  expect(rowOf(h, "line 200")).toBe(row);
  vim(h, "A more text");
  [row, height] = cursorRow(h);
  expect(height - 1 - row).toBe(so);
  for (let n = 0; n < 12; n++) {
    vim(h, `<CR>new line ${n}`);
    [row, height] = cursorRow(h);
    expect(height - 1 - row).toBe(so);
  }
  vim(h, "<Esc>");
  vim(h, "gg");
  for (let n = 0; n < 12; n++) {
    vim(h, "j");
  }
  expect(cursorRow(h)[0]).toBeLessThanOrEqual(12);
  vim(h, "20j");
  [row, height] = cursorRow(h);
  expect(height - 1 - row).toBe(so);
  vim(h, "10k");
  expect(cursorRow(h)[0]).toBeGreaterThanOrEqual(so);
});

test("the view scrolls past the end until the last line is halfway up", () => {
  const h = Harness.withNotes(80, 24, [["long", longNote()]]);
  open(h, "long");
  const height = textArea(h).height;
  const half = Math.floor((height - 1) / 2);
  vim(h, "Gzt");
  const last = rowOf(h, "line 200");
  expect(last).toBe(height - 1 - half);
  expect(editorRows(h).length).toBe(last + 1);
  vim(h, "5<C-e>");
  expect(rowOf(h, "line 200")).toBe(last);
  vim(h, "zz");
  const mid = rowOf(h, "line 200");
  expect(Math.abs(mid - Math.floor(height / 2))).toBeLessThanOrEqual(1);
  vim(h, "3<C-y>");
  expect(rowOf(h, "line 200")).toBe(mid + 3);
  vim(h, "gg");
  expect(topLine(h)).toBe(0);
  vim(h, "G");
  expect(rowOf(h, "line 200")).toBe(height - 1 - so);
  const top = topLine(h);
  vim(h, "<C-d>");
  expect(topLine(h)).toBeGreaterThanOrEqual(top);
});

test("the wheel at the end scrolls past it three lines a notch and stops halfway", () => {
  const h = Harness.withNotes(100, 40, [["long", longNote()]]);
  open(h, "long");
  const t = textArea(h);
  vim(h, "G");
  const start = rowOf(h, "line 200");
  mouse(h, { t: "scrollDown" }, t.x + 2, t.y + 2);
  expect(rowOf(h, "line 200")).toBe(start - 3);
  for (let i = 0; i < 10; i++) {
    mouse(h, { t: "scrollDown" }, t.x + 2, t.y + 2);
  }
  const last = rowOf(h, "line 200");
  expect(last).toBe(t.height - 1 - Math.floor((t.height - 1) / 2));
  expect(cursorRow(h)[0]).toBeLessThanOrEqual(last);
  mouse(h, { t: "scrollUp" }, t.x + 2, t.y + 2);
  expect(rowOf(h, "line 200")).toBe(last + 3);
});

test("set scrolloff changes the margin", () => {
  const h = Harness.withNotes(80, 24, [["long", longNote()]]);
  open(h, "long");
  vim(h, ":set so=0<CR>");
  vim(h, "G");
  let [row, height] = cursorRow(h);
  expect(row).toBe(height - 1);
  vim(h, ":set scrolloff=2<CR>gg");
  vim(h, "G");
  [row, height] = cursorRow(h);
  expect(height - 1 - row).toBe(2);
  vim(h, ":set so=99<CR>");
  vim(h, "gg50j");
  [row, height] = cursorRow(h);
  expect(Math.abs(row - Math.floor(height / 2))).toBeLessThanOrEqual(1);
  vim(h, ":set so?<CR>");
  expect(screen(h)).toContain("scrolloff=99");
});

test("a picture at the end never draws into the empty rows or the status row", async () => {
  const png = encodePng(raster(160, 80, [250, 120, 20, 255]), 9);
  const src = `data:image/png;base64,${Buffer.from(png).toString("base64")}`;
  const body = `${Array.from({ length: 60 }, (_, i) => `line ${i + 1}\n`).join("")}![photo](${src})\nlast words`;
  const h = Harness.withNotes(100, 40, [["pics", body]]);
  open(h, "pics");
  const t = textArea(h);
  let seen = false;
  for (const keys of ["G", "Gzt", "Gzz", "G5<C-e>", "G3<C-y>", "Gk"]) {
    vim(h, keys);
    const painted = await coloured(h, [250, 120, 20]);
    const last = editorRows(h).indexOf("last words");
    seen = seen || painted.length > 0;
    for (const [y] of painted) {
      expect(y >= t.y && y < t.y + t.height).toBe(true);
      if (last !== -1) {
        expect(y).toBeLessThan(t.y + last);
      }
    }
  }
  expect(seen).toBe(true);
});
