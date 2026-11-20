import { strWidth } from "../core/text";
import { BOLD, CROSSED_OUT, DIM, indexOf, isIndexed, ITALIC, RESET, REVERSED, rgbOf, UNDERLINED, type Buffer, type Color } from "../view/buffer";

const SIZED = /^\x1b\]66;s=(\d+);(.*)\x07$/su;

type Block = { x: number; y: number; scale: number; cols: number; key: string; out: string };

function colour(c: Color, foreground: boolean): string {
  if (c === RESET) {
    return foreground ? "39" : "49";
  }
  if (isIndexed(c)) {
    return `${foreground ? "38" : "48"};5;${String(indexOf(c))}`;
  }
  const [r, g, b] = rgbOf(c);
  return `${foreground ? "38" : "48"};2;${String(r)};${String(g)};${String(b)}`;
}

function sgr(fg: Color, bg: Color, modifier: number): string {
  const parts = ["0", colour(fg, true), colour(bg, false)];
  const flags: [number, string][] = [[BOLD, "1"], [DIM, "2"], [ITALIC, "3"], [UNDERLINED, "4"], [REVERSED, "7"], [CROSSED_OUT, "9"]];
  for (const [bit, code] of flags) {
    if ((modifier & bit) !== 0) {
      parts.push(code);
    }
  }
  return `\x1b[${parts.join(";")}m`;
}

function at(x: number, y: number): string {
  return `\x1b[${String(y + 1)};${String(x + 1)}H`;
}

export function isSized(symbol: string): boolean {
  return SIZED.test(symbol);
}

function blocks(buffer: Buffer): Block[] {
  const out: Block[] = [];
  const area = buffer.area;
  for (let y = 0; y < area.height; y++) {
    for (let x = 0; x < area.width; x++) {
      const cell = buffer.content[y * area.width + x];
      const m = cell === undefined ? null : SIZED.exec(cell.symbol);
      if (cell === undefined || m === null) {
        continue;
      }
      const scale = Number(m[1]);
      const cols = Math.max(1, strWidth(m[2] ?? " ")) * scale;
      const out1 = `${at(x, y)}${sgr(cell.fg, cell.bg, cell.modifier)}${cell.symbol}`;
      out.push({ x, y, scale, cols, key: `${String(x)},${String(y)}:${out1}`, out: out1 });
    }
  }
  return out;
}

function repaint(buffer: Buffer, b: Block): string {
  const area = buffer.area;
  let s = "";
  for (let y = b.y; y < b.y + b.scale && y < area.height; y++) {
    s += at(b.x, y);
    for (let x = b.x; x < b.x + b.cols && x < area.width; x++) {
      const cell = buffer.content[y * area.width + x];
      const symbol = cell === undefined || cell.skip || isSized(cell.symbol) || cell.symbol === "" ? " " : cell.symbol;
      s += cell === undefined ? " " : `${sgr(cell.fg, cell.bg, cell.modifier)}${symbol}`;
      if (strWidth(symbol) > 1) {
        x += strWidth(symbol) - 1;
      }
    }
  }
  return s;
}

export class SizedOverlay {
  private shown: Block[] = [];

  frame(buffer: Buffer): string {
    const now = blocks(buffer);
    if (now.length === 0 && this.shown.length === 0) {
      return "";
    }
    const keys = new Set(now.map((b) => b.key));
    let out = "";
    for (const old of this.shown) {
      if (!keys.has(old.key)) {
        out += repaint(buffer, old);
      }
    }
    for (const b of now) {
      out += b.out;
    }
    this.shown = now;
    return out === "" ? "" : `\x1b7${out}\x1b[0m\x1b8`;
  }
}
