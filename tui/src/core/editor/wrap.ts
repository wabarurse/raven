import { charLen } from "../rope";
import { graphemeWidth, graphemes } from "../graphemes";

export const TAB_WIDTH = 4;

export type Row = { start: number; end: number };

function cellWidth(g: string, col: number): number {
  return g === "\t" ? TAB_WIDTH - (col % TAB_WIDTH) : graphemeWidth(g);
}

function isBreakSpace(g: string): boolean {
  return g === " " || g === "\t";
}

function isAsciiNoTab(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c >= 0x80 || c === 9) {
      return false;
    }
  }
  return true;
}

export function wrapLine(text: string, width: number): Row[] {
  return wrapLineHanging(text, width, 0);
}

export function wrapLineHanging(text: string, firstWidthIn: number, hang: number): Row[] {
  const firstWidth = Math.max(1, firstWidthIn);
  if (text.length <= firstWidth && isAsciiNoTab(text)) {
    return [{ start: 0, end: text.length }];
  }
  const restWidth = Math.max(1, firstWidth - hang);
  let width = firstWidth;
  const rows: Row[] = [];
  let rowStart = 0;
  let pos = 0;
  let col = 0;
  let lastBreak: number | null = null;
  let pending: string[] = [];
  for (const g of graphemes(text)) {
    const chars = charLen(g);
    const space = isBreakSpace(g);
    const w = cellWidth(g, col);
    if (col + w > width && col > 0 && !space) {
      if (lastBreak !== null && lastBreak > rowStart) {
        rows.push({ start: rowStart, end: lastBreak });
        width = restWidth;
        rowStart = lastBreak;
        col = 0;
        for (const p of pending) {
          col += cellWidth(p, col);
        }
        if (col + cellWidth(g, col) > width && col > 0) {
          rows.push({ start: rowStart, end: pos });
          width = restWidth;
          rowStart = pos;
          col = 0;
          pending = [];
        }
      } else {
        rows.push({ start: rowStart, end: pos });
        width = restWidth;
        rowStart = pos;
        col = 0;
        pending = [];
      }
      lastBreak = null;
    }
    col += cellWidth(g, col);
    pos += chars;
    if (space) {
      lastBreak = pos;
      pending = [];
    } else {
      pending.push(g);
    }
  }
  rows.push({ start: rowStart, end: pos });
  return rows;
}

export function rowStr(text: string, row: Row): string {
  const cs = Array.from(text);
  return cs.slice(row.start, row.end).join("");
}

export function display(text: string, row: Row): string {
  const slice = rowStr(text, row);
  if (!slice.includes("\t")) {
    return slice;
  }
  let out = "";
  let col = 0;
  for (const g of graphemes(slice)) {
    const w = cellWidth(g, col);
    out += g === "\t" ? " ".repeat(w) : g;
    col += w;
  }
  return out;
}

export function colOf(text: string, row: Row, at: number): number {
  let col = 0;
  let pos = row.start;
  for (const g of graphemes(rowStr(text, row))) {
    if (pos >= at) {
      break;
    }
    col += cellWidth(g, col);
    pos += charLen(g);
  }
  return col;
}

export function rowWidth(text: string, row: Row): number {
  return colOf(text, row, row.end);
}

export function offsetAtCol(text: string, row: Row, col: number): number {
  let at = 0;
  let pos = row.start;
  for (const g of graphemes(rowStr(text, row))) {
    const w = cellWidth(g, at);
    if (col < at + Math.max(1, w)) {
      return w > 1 && col >= at + Math.ceil(w / 2) ? pos + charLen(g) : pos;
    }
    at += w;
    pos += charLen(g);
  }
  return row.end;
}
