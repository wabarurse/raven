import { BOLD, Buffer, cellsOf, CROSSED_OUT, DIM, indexOf, isIndexed, ITALIC, RESET, REVERSED, rgbOf, UNDERLINED, type Color, type Style } from "./buffer";

export function screenText(buffer: Buffer): string {
  const a = buffer.area;
  let out = "";
  for (let y = a.y; y < a.y + a.height; y++) {
    let line = "";
    let skip = 0;
    for (let x = a.x; x < a.x + a.width; x++) {
      if (skip > 0) {
        skip -= 1;
        continue;
      }
      const symbol = buffer.cell(x, y)?.symbol ?? " ";
      line += symbol;
      skip = cellsOf(symbol) - 1;
    }
    out += `${line.trimEnd()}\n`;
  }
  return out;
}

function colorName(c: Color): string {
  if (c === RESET) {
    return "-";
  }
  if (isIndexed(c)) {
    return `i${String(indexOf(c))}`;
  }
  return `#${rgbOf(c)
    .map((v) => v.toString(16).padStart(2, "0"))
    .join("")}`;
}

type Look = { fg: Color; bg: Color; mods: number };

function look(s: Style): Look {
  return { fg: s.fg ?? RESET, bg: s.bg ?? RESET, mods: s.add };
}

function same(a: Look, b: Look): boolean {
  return a.fg === b.fg && a.bg === b.bg && a.mods === b.mods;
}

function describe(l: Look): string {
  let out = `${colorName(l.fg)} on ${colorName(l.bg)}`;
  const flags: Array<[number, string]> = [
    [BOLD, "bold"],
    [DIM, "dim"],
    [ITALIC, "italic"],
    [UNDERLINED, "underline"],
    [REVERSED, "reversed"],
    [CROSSED_OUT, "strike"],
  ];
  for (const [flag, name] of flags) {
    if ((l.mods & flag) !== 0) {
      out += ` ${name}`;
    }
  }
  return out;
}

export function screenStyles(buffer: Buffer, base: Style): string {
  const a = buffer.area;
  const baseLook = look(base);
  let out = "";
  for (let y = a.y; y < a.y + a.height; y++) {
    let run: { start: number; look: Look } | null = null;
    let wide: { left: number; look: Look } | null = null;
    for (let x = a.x; x <= a.x + a.width; x++) {
      let current: Look | null = null;
      if (x < a.x + a.width) {
        if (wide !== null) {
          current = wide.look;
          wide = wide.left > 1 ? { left: wide.left - 1, look: wide.look } : null;
        } else {
          const cell = buffer.cell(x, y);
          const l: Look = cell === null ? baseLook : { fg: cell.fg, bg: cell.bg, mods: cell.modifier };
          const extra = cellsOf(cell?.symbol ?? " ") - 1;
          wide = extra > 0 ? { left: extra, look: l } : null;
          current = l;
        }
      }
      if (run !== null && (current === null || !same(current, run.look))) {
        if (!same(run.look, baseLook)) {
          out += `${String(y).padStart(3)}  ${String(run.start).padStart(3)}..${String(x).padEnd(3)}  ${describe(run.look)}\n`;
        }
        run = null;
      }
      if (run === null && current !== null) {
        run = { start: x, look: current };
      }
    }
  }
  return out;
}
