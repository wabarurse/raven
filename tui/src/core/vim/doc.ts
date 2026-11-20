import { Rope } from "../rope";
import { CLASSES } from "./classes";

export type Pos = { line: number; col: number };

export function pos(line: number, col: number): Pos {
  return { line, col };
}

export function samePos(a: Pos, b: Pos): boolean {
  return a.line === b.line && a.col === b.col;
}

export function comparePos(a: Pos, b: Pos): number {
  return a.line !== b.line ? a.line - b.line : a.col - b.col;
}

export function minPos(a: Pos, b: Pos): Pos {
  return comparePos(a, b) <= 0 ? a : b;
}

export function maxPos(a: Pos, b: Pos): Pos {
  return comparePos(a, b) >= 0 ? a : b;
}

export const NUL = "\0";

export class Doc {
  readonly rope: Rope;

  constructor(rope: Rope) {
    this.rope = rope;
  }

  lines(): number {
    return this.rope.lenLines();
  }

  lastLine(): number {
    return this.lines() - 1;
  }

  len(line: number): number {
    return this.rope.lineLen(line);
  }

  isEmptyLine(line: number): boolean {
    return this.len(line) === 0;
  }

  line(line: number): string {
    const start = this.rope.lineToChar(line);
    return this.rope.slice(start, start + this.len(line));
  }

  lineChars(line: number): string[] {
    return Array.from(this.line(line));
  }

  ch(p: Pos): string {
    const len = this.len(p.line);
    if (p.col < len) {
      return this.rope.char(this.rope.lineToChar(p.line) + p.col);
    }
    return NUL;
  }

  lineStart(line: number): number {
    return this.rope.lineToChar(line);
  }

  offset(p: Pos): number {
    return this.lineStart(p.line) + Math.min(p.col, this.len(p.line));
  }

  pos(offset: number): Pos {
    const at = Math.min(offset, this.rope.lenChars());
    const line = this.rope.charToLine(at);
    return pos(line, at - this.lineStart(line));
  }

  text(from: number, to: number): string {
    return this.rope.slice(from, to);
  }

  firstNonBlank(line: number): number {
    let n = 0;
    for (const c of this.line(line)) {
      if (c === " " || c === "\t") {
        n++;
      } else {
        break;
      }
    }
    return n;
  }

  maxCol(line: number): number {
    return Math.max(0, this.len(line) - 1);
  }

  isWhite(line: number): boolean {
    for (const c of this.line(line)) {
      if (c !== " " && c !== "\t") {
        return false;
      }
    }
    return true;
  }

  inc(p: Pos): number {
    const len = this.len(p.line);
    if (p.col < len) {
      p.col += 1;
      return p.col < len ? 0 : 2;
    }
    if (p.line < this.lastLine()) {
      p.line += 1;
      p.col = 0;
      return 1;
    }
    return -1;
  }

  incl(p: Pos): number {
    const r = this.inc(p);
    return r >= 1 && p.col > 0 ? this.inc(p) : r;
  }

  dec(p: Pos): number {
    if (p.col > 0) {
      const len = this.len(p.line);
      p.col = Math.min(p.col, len) - 1;
      return 0;
    }
    if (p.line > 0) {
      p.line -= 1;
      p.col = this.len(p.line);
      return 1;
    }
    return -1;
  }

  decl(p: Pos): number {
    const r = this.dec(p);
    return r === 1 && p.col > 0 ? this.dec(p) : r;
  }

  cls(p: Pos, bigword: boolean): number {
    const c = charClass(this.ch(p));
    return c !== 0 && bigword ? 1 : c;
  }
}

function code(c: string): number {
  return c.codePointAt(0) ?? 0;
}

export function isAsciiAlnum(c: string): boolean {
  return /^[A-Za-z0-9]$/.test(c);
}

export function isWordChar(c: string): boolean {
  const u = code(c);
  return isAsciiAlnum(c) || c === "_" || (u >= 0xc0 && u <= 0xff) || (u >= 0x100 && charClass(c) >= 2);
}

export function isBlank(c: string): boolean {
  return c === " " || c === "\t";
}

export function charClass(c: string): number {
  const u = code(c);
  if (u < 0x100) {
    if (c === " " || c === "\t" || c === NUL || c === "" || u === 0xa0) {
      return 0;
    }
    if (isAsciiAlnum(c) || c === "_" || u >= 0xc0) {
      return 2;
    }
    return 1;
  }
  if ((u >= 0x1f300 && u <= 0x1faff) || (u >= 0x2600 && u <= 0x27bf)) {
    return 3;
  }
  let lo = 0;
  let hi = CLASSES.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const row = CLASSES[mid];
    if (row === undefined) {
      break;
    }
    if (row[1] < u) {
      lo = mid + 1;
    } else if (row[0] > u) {
      hi = mid - 1;
    } else {
      return row[2];
    }
  }
  return 2;
}
