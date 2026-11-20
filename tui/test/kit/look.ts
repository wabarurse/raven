import { viewRowText } from "../../src/core/editor/core";
import { label, mode } from "../../src/app/vim/session";
import { selFrom, selTo } from "../../src/core/editor/core";
import { strWidth } from "../../src/core/text";
import { areas, chrome } from "../../src/app/screens/noteLayout";
import { visualText } from "../../src/app/vim/session";
import { BOLD, bottom, right, type Rect } from "../../src/view/buffer";
import { draw, screen } from "./drive";
import type { Harness } from "./harness";

export function textArea(h: Harness): Rect {
  return areas(h.app.layout().note, chrome(h.app)).text;
}

export function find(h: Harness, needle: string): [number, number] | null {
  const buffer = draw(h).buffer;
  const area = buffer.area;
  for (let y = area.y; y < bottom(area); y++) {
    let line = "";
    const columns: number[] = [];
    let skip = 0;
    for (let x = area.x; x < right(area); x++) {
      if (skip > 0) {
        skip -= 1;
        continue;
      }
      const symbol = buffer.cell(x, y)?.symbol ?? " ";
      for (let i = 0; i < symbol.length; i++) {
        columns.push(x);
      }
      line += symbol;
      skip = Math.max(0, strWidth(symbol) - 1);
    }
    const at = line.indexOf(needle);
    if (at !== -1) {
      return [columns[at] ?? 0, y];
    }
  }
  return null;
}

export function cellOf(h: Harness, needle: string): [number, number] {
  const found = find(h, needle);
  if (found === null) {
    throw new Error(`${needle} is not on screen:\n${screen(h)}`);
  }
  return found;
}

export function region(h: Harness, area: Rect): string {
  return screen(h)
    .split("\n")
    .slice(area.y, area.y + area.height)
    .map((line) => [...line].slice(area.x, area.x + area.width).join(""))
    .join("\n");
}

export function selected(h: Harness): string | null {
  const v = visualText(h.app);
  if (v !== null) {
    return v;
  }
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  const s = open.editor.selection();
  return selFrom(s) === selTo(s) ? null : open.editor.rope().slice(selFrom(s), selTo(s));
}

export function count(h: Harness, needle: string): number {
  return screen(h).split(needle).length - 1;
}

export function editorRows(h: Harness): string[] {
  draw(h);
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  return open.editor.view().rows.map((r) => viewRowText(r));
}

export function caret(h: Harness): number {
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  return open.editor.selection().head;
}

export function modeName(h: Harness): string {
  return label(mode(h.app));
}

export function cursorLine(h: Harness): number {
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  return open.editor.rope().charToLine(h.app.vim.engine.cursorOffset(open.editor));
}

export function cursorCell(h: Harness): [number, number] {
  const c = draw(h).cursor;
  if (c === null) {
    throw new Error("the caret is shown");
  }
  return c;
}

export function fgAt(h: Harness, x: number, y: number): number | null {
  const c = draw(h).buffer.cell(x, y);
  return c === null ? null : c.fg;
}

export function styleAt(h: Harness, x: number, y: number): { fg: number; bg: number } {
  const c = draw(h).buffer.cell(x, y);
  return c === null ? { fg: -99, bg: -99 } : { fg: c.fg, bg: c.bg };
}

export function boldAt(h: Harness, x: number, y: number): boolean {
  const c = draw(h).buffer.cell(x, y);
  return c !== null && (c.modifier & BOLD) !== 0;
}
