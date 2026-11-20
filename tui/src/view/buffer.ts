import { graphemes } from "../core/graphemes";
import { strWidth } from "../core/text";
import type { Placement } from "./picture";

export type Color = number;

export const RESET: Color = -1;

export function rgb(r: number, g: number, b: number): Color {
  return (r << 16) | (g << 8) | b;
}

export function indexed(n: number): Color {
  return -2 - n;
}

export function isIndexed(c: Color): boolean {
  return c <= -2;
}

export function indexOf(c: Color): number {
  return -2 - c;
}

export function rgbOf(c: Color): [number, number, number] {
  return [(c >> 16) & 255, (c >> 8) & 255, c & 255];
}

export const BOLD = 1;
export const DIM = 2;
export const ITALIC = 4;
export const UNDERLINED = 8;
export const REVERSED = 64;
export const CROSSED_OUT = 256;

export type Style = { fg: Color | null; bg: Color | null; underline: Color | null; add: number; sub: number };

export const PLAIN: Style = { fg: null, bg: null, underline: null, add: 0, sub: 0 };

export function style(parts: Partial<Style> = {}): Style {
  return { ...PLAIN, ...parts };
}

export function fg(s: Style, c: Color): Style {
  return { ...s, fg: c };
}

export function bg(s: Style, c: Color): Style {
  return { ...s, bg: c };
}

export function addMod(s: Style, m: number): Style {
  return { ...s, add: s.add | m, sub: s.sub & ~m };
}

export function removeMod(s: Style, m: number): Style {
  return { ...s, add: s.add & ~m, sub: s.sub | m };
}

export function patch(base: Style, over: Style): Style {
  return {
    fg: over.fg ?? base.fg,
    bg: over.bg ?? base.bg,
    underline: over.underline ?? base.underline,
    add: (base.add & ~over.sub) | over.add,
    sub: (base.sub & ~over.add) | over.sub,
  };
}

export type Rect = { x: number; y: number; width: number; height: number };

export function rect(x: number, y: number, width: number, height: number): Rect {
  return { x, y, width, height };
}

export function right(r: Rect): number {
  return r.x + r.width;
}

export function bottom(r: Rect): number {
  return r.y + r.height;
}

export function intersection(a: Rect, b: Rect): Rect {
  const x1 = Math.max(a.x, b.x);
  const y1 = Math.max(a.y, b.y);
  const x2 = Math.min(right(a), right(b));
  const y2 = Math.min(bottom(a), bottom(b));
  return { x: x1, y: y1, width: Math.max(0, x2 - x1), height: Math.max(0, y2 - y1) };
}

export function isEmpty(r: Rect): boolean {
  return r.width === 0 || r.height === 0;
}

export class Cell {
  symbol = " ";
  fg: Color = RESET;
  bg: Color = RESET;
  underline: Color = RESET;
  modifier = 0;
  skip = false;
  forcedWidth: number | null = null;

  reset(): void {
    this.symbol = " ";
    this.fg = RESET;
    this.bg = RESET;
    this.underline = RESET;
    this.modifier = 0;
    this.skip = false;
    this.forcedWidth = null;
  }

  setStyle(s: Style): this {
    if (s.fg !== null) {
      this.fg = s.fg;
    }
    if (s.bg !== null) {
      this.bg = s.bg;
    }
    if (s.underline !== null) {
      this.underline = s.underline;
    }
    this.modifier = (this.modifier | s.add) & ~s.sub;
    return this;
  }

  setSymbol(symbol: string): this {
    this.symbol = symbol;
    return this;
  }

  style(): Style {
    return { fg: this.fg, bg: this.bg, underline: this.underline, add: this.modifier, sub: 0 };
  }
}

function hasControl(g: string): boolean {
  for (const ch of g) {
    const c = ch.codePointAt(0) ?? 0;
    if (c < 0x20 || (c >= 0x7f && c < 0xa0)) {
      return true;
    }
  }
  return false;
}

export class Buffer {
  area: Rect;
  content: Cell[];
  pictures: Placement[] = [];

  constructor(area: Rect) {
    this.area = area;
    this.content = Array.from({ length: area.width * area.height }, () => new Cell());
  }

  index(x: number, y: number): number {
    return (y - this.area.y) * this.area.width + (x - this.area.x);
  }

  inside(x: number, y: number): boolean {
    return x >= this.area.x && x < right(this.area) && y >= this.area.y && y < bottom(this.area);
  }

  cell(x: number, y: number): Cell | null {
    if (!this.inside(x, y)) {
      return null;
    }
    return this.content[this.index(x, y)] ?? null;
  }

  reset(): void {
    for (const c of this.content) {
      c.reset();
    }
    this.pictures = [];
  }

  resize(area: Rect): void {
    this.area = area;
    this.content = Array.from({ length: area.width * area.height }, () => new Cell());
  }

  setString(x: number, y: number, text: string, s: Style): [number, number] {
    return this.setStringn(x, y, text, Number.MAX_SAFE_INTEGER, s);
  }

  setStringn(xIn: number, y: number, text: string, maxWidth: number, s: Style): [number, number] {
    let x = xIn;
    let remaining = Math.min(maxWidth, right(this.area) - x);
    if (remaining <= 0 || !this.inside(x, y)) {
      return [x, y];
    }
    for (const g of graphemes(text)) {
      if (hasControl(g)) {
        continue;
      }
      const w = strWidth(g);
      if (w === 0) {
        continue;
      }
      if (w > remaining) {
        break;
      }
      remaining -= w;
      const c = this.cell(x, y);
      if (c !== null) {
        c.setSymbol(g).setStyle(s);
      }
      const next = x + w;
      x += 1;
      while (x < next) {
        const r = this.cell(x, y);
        if (r !== null) {
          r.reset();
        }
        x += 1;
      }
    }
    return [x, y];
  }

  setStyle(area: Rect, s: Style): void {
    const a = intersection(this.area, area);
    for (let y = a.y; y < bottom(a); y++) {
      for (let x = a.x; x < right(a); x++) {
        const c = this.cell(x, y);
        if (c !== null) {
          c.setStyle(s);
        }
      }
    }
  }
}

export function cellsOf(symbol: string): number {
  return Math.max(1, strWidth(symbol));
}
