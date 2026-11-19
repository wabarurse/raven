export class Rope {
  private text: string;
  private count: number;
  private starts: number[];
  private units: Uint32Array | null;

  constructor(text = "") {
    this.text = text;
    this.count = 0;
    this.starts = [0];
    this.units = null;
    this.index();
  }

  private index(): void {
    const text = this.text;
    const starts = [0];
    let wide = false;
    let count = 0;
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
        const next = text.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          wide = true;
          i++;
        }
      }
      count++;
      if (code === 10) {
        starts.push(count);
      }
    }
    this.count = count;
    this.starts = starts;
    if (wide) {
      const units = new Uint32Array(count + 1);
      let at = 0;
      for (let i = 0; i < count; i++) {
        units[i] = at;
        const code = text.charCodeAt(at);
        if (code >= 0xd800 && code <= 0xdbff && at + 1 < text.length) {
          const next = text.charCodeAt(at + 1);
          at += next >= 0xdc00 && next <= 0xdfff ? 2 : 1;
        } else {
          at += 1;
        }
      }
      units[count] = text.length;
      this.units = units;
    } else {
      this.units = null;
    }
  }

  unit(char: number): number {
    const at = Math.max(0, Math.min(char, this.count));
    if (this.units === null) {
      return at;
    }
    return this.units[at] ?? this.text.length;
  }

  charOfUnit(unit: number): number {
    if (this.units === null) {
      return Math.max(0, Math.min(unit, this.count));
    }
    let lo = 0;
    let hi = this.count;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if ((this.units[mid] ?? 0) <= unit) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  lenChars(): number {
    return this.count;
  }

  lenUnits(): number {
    return this.text.length;
  }

  lenLines(): number {
    return this.starts.length;
  }

  lineToChar(line: number): number {
    if (line >= this.starts.length) {
      return this.count;
    }
    return this.starts[line] ?? 0;
  }

  charToLine(char: number): number {
    const at = Math.min(char, this.count);
    let lo = 0;
    let hi = this.starts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if ((this.starts[mid] ?? 0) <= at) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  line(line: number): string {
    const from = this.lineToChar(line);
    const to = line + 1 < this.starts.length ? this.lineToChar(line + 1) : this.count;
    return this.slice(from, to);
  }

  lineLen(line: number): number {
    const from = this.lineToChar(line);
    const to = line + 1 < this.starts.length ? this.lineToChar(line + 1) - 1 : this.count;
    return Math.max(0, to - from);
  }

  slice(from: number, to: number): string {
    const a = Math.max(0, Math.min(from, this.count));
    const b = Math.max(a, Math.min(to, this.count));
    return this.text.slice(this.unit(a), this.unit(b));
  }

  char(at: number): string {
    if (at < 0 || at >= this.count) {
      return "";
    }
    return this.text.slice(this.unit(at), this.unit(at + 1));
  }

  toString(): string {
    return this.text;
  }

  splice(at: number, remove: number, insert: string): string {
    const a = Math.max(0, Math.min(at, this.count));
    const b = Math.max(a, Math.min(a + remove, this.count));
    const ua = this.unit(a);
    const ub = this.unit(b);
    const removed = this.text.slice(ua, ub);
    this.text = this.text.slice(0, ua) + insert + this.text.slice(ub);
    this.index();
    return removed;
  }

  insert(at: number, text: string): void {
    this.splice(at, 0, text);
  }

  remove(from: number, to: number): void {
    this.splice(from, Math.max(0, to - from), "");
  }

  clone(): Rope {
    return new Rope(this.text);
  }
}

export function chars(text: string): string[] {
  return Array.from(text);
}

export function charLen(text: string): number {
  let count = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        i++;
      }
    }
    count++;
  }
  return count;
}
