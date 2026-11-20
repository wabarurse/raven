import { RGBA, TextAttributes, type OptimizedBuffer } from "@opentui/core";
import { strWidth } from "../core/text";
import { isSized } from "./sized";
import { BOLD, CROSSED_OUT, DIM, indexOf, isIndexed, ITALIC, RESET, REVERSED, rgbOf, UNDERLINED, type Buffer, type Color } from "../view/buffer";

const cache = new Map<string, RGBA>();

function rgba(c: Color, foreground: boolean): RGBA {
  const key = `${c}:${foreground ? "f" : "b"}`;
  const hit = cache.get(key);
  if (hit !== undefined) {
    return hit;
  }
  let made: RGBA;
  if (c === RESET) {
    made = foreground ? RGBA.defaultForeground() : RGBA.defaultBackground();
  } else if (isIndexed(c)) {
    made = RGBA.fromIndex(indexOf(c));
  } else {
    const [r, g, b] = rgbOf(c);
    made = RGBA.fromInts(r, g, b, 255);
  }
  cache.set(key, made);
  return made;
}

function attributes(modifier: number): number {
  let out = 0;
  if ((modifier & BOLD) !== 0) {
    out |= TextAttributes.BOLD;
  }
  if ((modifier & DIM) !== 0) {
    out |= TextAttributes.DIM;
  }
  if ((modifier & ITALIC) !== 0) {
    out |= TextAttributes.ITALIC;
  }
  if ((modifier & UNDERLINED) !== 0) {
    out |= TextAttributes.UNDERLINE;
  }
  if ((modifier & REVERSED) !== 0) {
    out |= TextAttributes.INVERSE;
  }
  if ((modifier & CROSSED_OUT) !== 0) {
    out |= TextAttributes.STRIKETHROUGH;
  }
  return out;
}

export function blit(from: Buffer, to: OptimizedBuffer): void {
  const area = from.area;
  for (let y = 0; y < area.height && y < to.height; y++) {
    let covered = 0;
    for (let x = 0; x < area.width && x < to.width; x++) {
      const cell = from.content[y * area.width + x];
      if (covered > 0) {
        covered -= 1;
        continue;
      }
      if (cell === undefined) {
        continue;
      }
      if (cell.skip) {
        to.setCell(x, y, " ", rgba(cell.fg, true), rgba(cell.bg, false), 0);
        continue;
      }
      covered = cell.forcedWidth === null ? Math.max(0, strWidth(cell.symbol) - 1) : cell.forcedWidth - 1;
      const symbol = cell.symbol === "" || isSized(cell.symbol) ? " " : cell.symbol;
      to.setCell(x, y, symbol, rgba(cell.fg, true), rgba(cell.bg, false), attributes(cell.modifier));
    }
  }
}
