import { resize, type Raster } from "../../core/image/raster";
import { rgb, type Buffer, type Rect } from "../../view/buffer";
import type { PixelRows } from "../../view/picture";
import type { Graphics } from "./graphics";

export type Fit = { cols: number; rows: number };

export function fittedPixels(size: [number, number], fit: Fit, cell: [number, number]): [number, number] {
  const w = Math.max(1, size[0]);
  const h = Math.max(1, size[1]);
  const boxW = Math.max(1, fit.cols) * Math.max(1, cell[0]);
  const scale = fit.rows === 0 ? boxW / w : Math.min(boxW / w, (fit.rows * Math.max(1, cell[1])) / h);
  return [Math.max(1, Math.round(w * scale)), Math.max(1, Math.round(h * scale))];
}

export function cellsFor(px: [number, number], cell: [number, number]): [number, number] {
  const cw = Math.max(1, cell[0]);
  const ch = Math.max(1, cell[1]);
  return [Math.min(Math.ceil(px[0] / cw), 65535), Math.min(Math.ceil(px[1] / ch), 65535)];
}

export type HalfBlock = { upper: [number, number, number]; lower: [number, number, number]; char: string };

export type Rows = { t: "halfblocks"; width: number; height: number; cells: HalfBlock[] } | PixelRows;

let nextId = 0;

export function kittyId(): number {
  const seed = Math.imul(process.pid, 2_654_435_761) >>> 0;
  for (;;) {
    const n = nextId;
    nextId += 1;
    const id = ((seed + Math.imul(n, 97)) | 1) >>> 0;
    if (id !== 0) {
      return id;
    }
  }
}

function luminance(c: [number, number, number]): number {
  return 2126 * c[0] + 7152 * c[1] + 722 * c[2];
}

export function halfblocks(image: Raster, width: number, height: number): HalfBlock[] {
  const img = resize(image, width, height * 2);
  const cells: HalfBlock[] = [];
  for (let i = 0; i < width * height; i++) {
    cells.push({ upper: [0, 0, 0], lower: [0, 0, 0], char: "\u2580" });
  }
  for (let y = 0; y < img.height; y++) {
    for (let x = 0; x < img.width; x++) {
      const i = (y * img.width + x) * 4;
      const p: [number, number, number] = [img.data[i] ?? 0, img.data[i + 1] ?? 0, img.data[i + 2] ?? 0];
      const cell = cells[x + width * Math.floor(y / 2)];
      if (cell !== undefined) {
        if (y % 2 === 0) {
          cell.upper = p;
        } else {
          cell.lower = p;
        }
      }
    }
  }
  for (const hb of cells) {
    if (hb.upper.every((v, i) => v === hb.lower[i])) {
      hb.char = " ";
    } else if (luminance(hb.lower) > luminance(hb.upper)) {
      const t = hb.upper;
      hb.upper = hb.lower;
      hb.lower = t;
      hb.char = "\u2584";
    }
  }
  return cells;
}

export type Small = (cells: [number, number]) => Raster;

export function sliced(image: Raster, fit: Fit, cell: [number, number], graphics: Graphics, tmux: boolean, small: Small | null, scale: (img: Raster, w: number, h: number) => Raster): { ok: true; data: [Rows, [number, number]] } | { ok: false; error: string } {
  const px = fittedPixels([image.width, image.height], fit, cell);
  const cells = cellsFor(px, cell);
  const w = Math.max(1, cells[0]);
  const h = Math.max(1, cells[1]);
  if (graphics === "off") {
    return { ok: false, error: "images are switched off" };
  }
  if (graphics === "halfblocks") {
    const source = small === null ? image : small(cells);
    return { ok: true, data: [{ t: "halfblocks", width: w, height: h, cells: halfblocks(source, w, h) }, [w, h]] };
  }
  const scaled = scale(image, px[0], px[1]);
  const height = graphics === "iterm2" ? Math.min(h, Math.ceil(scaled.height / Math.max(1, cell[1]))) : h;
  const rows: Rows = { t: "pixels", graphics, width: w, height, image: scaled, cell, tmux, id: kittyId() };
  return { ok: true, data: [rows, [w, height]] };
}

export function renderRows(rows: Rows, area: Rect, skip: number, buf: Buffer): void {
  const shown = Math.min(Math.max(0, rows.height - skip), area.height);
  if (shown === 0 || area.width === 0) {
    return;
  }
  if (rows.t === "halfblocks") {
    const width = Math.min(rows.width, area.width);
    for (let y = 0; y < shown; y++) {
      for (let x = 0; x < width; x++) {
        const hb = rows.cells[(skip + y) * rows.width + x];
        const c = buf.cell(area.x + x, area.y + y);
        if (hb !== undefined && c !== null) {
          c.fg = rgb(hb.upper[0], hb.upper[1], hb.upper[2]);
          c.bg = rgb(hb.lower[0], hb.lower[1], hb.lower[2]);
          c.setSymbol(hb.char);
        }
      }
    }
    return;
  }
  if (rows.graphics !== "kitty" && area.width < rows.width) {
    return;
  }
  const width = Math.min(rows.width, area.width);
  const at: Rect = { x: area.x, y: area.y, width, height: shown };
  for (let y = 0; y < shown; y++) {
    for (let x = 0; x < width; x++) {
      const c = buf.cell(at.x + x, at.y + y);
      if (c !== null) {
        c.reset();
        c.skip = true;
      }
    }
  }
  buf.pictures.push({ area: at, skip, rows });
}
