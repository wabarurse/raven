import { charWidth, strWidth } from "../core/text";
import { bottom, intersection, isEmpty, right, type Buffer, type Rect, type Style } from "./buffer";

export function clear(buf: Buffer, area: Rect): void {
  const a = intersection(buf.area, area);
  for (let y = a.y; y < bottom(a); y++) {
    for (let x = a.x; x < right(a); x++) {
      const c = buf.cell(x, y);
      if (c !== null) {
        c.reset();
      }
    }
  }
}

export function block(buf: Buffer, area: Rect, s: Style): void {
  const a = intersection(area, buf.area);
  if (isEmpty(a)) {
    return;
  }
  buf.setStyle(a, s);
}

function put(buf: Buffer, x: number, y: number, symbol: string, s: Style): void {
  const c = buf.cell(x, y);
  if (c !== null) {
    c.setSymbol(symbol).setStyle(s);
  }
}

export function borderedBlock(buf: Buffer, area: Rect, s: Style, border: Style, title: string | null): void {
  const a = intersection(area, buf.area);
  if (isEmpty(a)) {
    return;
  }
  buf.setStyle(a, s);
  const l = a.x;
  const t = a.y;
  const r = Math.max(0, right(a) - 1);
  const b = Math.max(0, bottom(a) - 1);
  for (let y = t + 1; y <= b - 1; y++) {
    put(buf, l, y, "│", border);
    put(buf, r, y, "│", border);
  }
  for (let x = l + 1; x <= r - 1; x++) {
    put(buf, x, t, "─", border);
    put(buf, x, b, "─", border);
  }
  put(buf, r, b, "┘", border);
  put(buf, r, t, "┐", border);
  put(buf, l, b, "└", border);
  put(buf, l, t, "┌", border);
  if (title !== null) {
    const width = Math.max(0, a.width - 2);
    const w = Math.min(strWidth(title), width);
    if (w > 0) {
      buf.setStringn(l + 1, t, title, w, { fg: null, bg: null, underline: null, add: 0, sub: 0 });
    }
  }
}

export function inner(area: Rect): Rect {
  const x = Math.min(area.x + 1, right(area));
  const y = Math.min(area.y + 1, bottom(area));
  return { x, y, width: Math.max(0, area.width - 2), height: Math.max(0, area.height - 2) };
}

export function centeredLine(buf: Buffer, area: Rect, text: string, s: Style): void {
  if (area.width === 0 || area.height === 0) {
    return;
  }
  buf.setStyle({ x: area.x, y: area.y, width: area.width, height: 1 }, s);
  const w = Math.min(strWidth(text), area.width);
  const x = area.x + Math.floor((area.width - w) / 2);
  buf.setStringn(x, area.y, text, w, s);
}

export function fit(text: string, width: number): string {
  if (strWidth(text) <= width) {
    return text;
  }
  let out = "";
  let used = 0;
  for (const c of text) {
    const w = charWidth(c);
    if (used + w + 1 > width) {
      break;
    }
    out += c;
    used += w;
  }
  if (width > 0) {
    out += "…";
  }
  return out;
}
