import { attachmentId } from "../../core/attachments";
import { cellsFor, type Rows } from "./encode";

export const ZOOM_ONE = 10_000;
export const STRIP_BAND = 3;
export const STRIP_WHOLE = 6;
export const MAX_WIDTH = 4096;

export type Graphics = "off" | "halfblocks" | "kitty" | "iterm2" | "sixel";

export const ALL_GRAPHICS: readonly Graphics[] = ["off", "halfblocks", "kitty", "iterm2", "sixel"];

export function graphicsNamed(name: string): Graphics | null {
  return ALL_GRAPHICS.find((g) => g === name) ?? null;
}

export function pixels(g: Graphics): boolean {
  return g === "kitty" || g === "iterm2" || g === "sixel";
}

export type PictureKey = {
  src: string;
  cols: number;
  rows: number;
  zoom: number;
  centre: [number, number];
  graphics: Graphics;
  cell: [number, number];
  page: number;
  tmux: boolean;
  band: [number, number] | null;
};

export function boxedKey(src: string, cols: number, rows: number, graphics: Graphics, cell: [number, number]): PictureKey {
  return { src, cols, rows, zoom: ZOOM_ONE, centre: [500, 500], graphics, cell, page: 0, tmux: false, band: null };
}

export function keyId(k: PictureKey): string {
  const band = k.band === null ? "-" : `${k.band[0]},${k.band[1]}`;
  return [k.src, k.cols, k.rows, k.zoom, k.centre.join(","), k.graphics, k.cell.join(","), k.page, k.tmux ? 1 : 0, band].join("|");
}

export function isStrip(k: PictureKey): boolean {
  return k.rows === 0;
}

export function heightFor(size: [number, number], width: number): number {
  if (size[0] <= 0) {
    return width;
  }
  return Math.max(1, Math.round((size[1] * width) / size[0]));
}

export type Strip = { pixels: [number, number]; rows: number; cols: number };

export function strip(size: [number, number], cols: number, zoom: number, cell: [number, number]): Strip {
  const raw = Math.floor((Math.max(1, cols) * Math.max(1, cell[0]) * Math.max(1, zoom)) / ZOOM_ONE);
  const width = Math.min(Math.max(raw, 1), MAX_WIDTH);
  const height = heightFor([Math.max(1, size[0]), Math.max(1, size[1])], width);
  const [c, r] = cellsFor([width, height], cell);
  return { pixels: [width, height], rows: r, cols: c };
}

export function banded(s: Strip, viewRows: number): boolean {
  return s.rows > Math.max(1, viewRows) * STRIP_WHOLE;
}

export type Picture = { rows: Rows; size: [number, number]; firstRow: number };

export type PdfText = { pages: string[]; outline: [string, number, number][]; sizes: [number, number][]; renderer: string | null };

export function emptyPdf(): PdfText {
  return { pages: [], outline: [], sizes: [], renderer: null };
}

export function pageCount(p: PdfText): number {
  return Math.max(p.sizes.length, p.pages.length, 1);
}

export function pageSize(p: PdfText, page: number): [number, number] | null {
  return page < 1 ? null : (p.sizes[page - 1] ?? null);
}

export type Info =
  | { t: "image"; width: number; height: number }
  | { t: "pdf"; pdf: PdfText }
  | { t: "video"; thumbnail: [number, number] | null };

export type Answer<T> = { ok: true; data: T } | { ok: false; error: string };

export function sourceKey(src: string): string {
  const id = attachmentId(src);
  if (id !== null) {
    return `file:${id}`;
  }
  const hash = src.indexOf("#");
  return hash < 0 ? src : src.slice(0, hash);
}

export function fileOf(src: string): string | null {
  return src.startsWith("file:") ? src.slice(5) : null;
}
