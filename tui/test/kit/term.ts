import { inflateSync } from "node:zlib";
import { decode } from "../../src/core/image/decode";
import { crop, raster, type Raster } from "../../src/core/image/raster";
import { strWidth } from "../../src/core/text";
import { decodeSixel } from "./sixel";

type Cell = { text: string };
type Placement = { row: number; col: number; c: number; r: number; x: number; y: number; w: number; h: number; id: number };
type Pending = { id: number; keys: Map<string, string>; payload: string };

function stringUntil(raw: string, from: number, bel: boolean): [string, number] {
  for (let i = from; i < raw.length; i++) {
    if (bel && raw[i] === "\x07") {
      return [raw.slice(from, i), i + 1];
    }
    if (raw[i] === "\x1b" && raw[i + 1] === "\\") {
      return [raw.slice(from, i), i + 2];
    }
  }
  return [raw.slice(from), raw.length];
}

function keysOf(text: string): Map<string, string> {
  return new Map(text.split(",").filter((p) => p.includes("=")).map((p): [string, string] => [p.slice(0, p.indexOf("=")), p.slice(p.indexOf("=") + 1)]));
}

export class Screen {
  readonly cols: number;
  readonly rows: number;
  readonly cell: [number, number];
  private cells: Cell[];
  private layer: Raster;
  private images = new Map<number, Raster>();
  private placements = new Map<string, Placement>();
  private pending: Pending | null = null;
  private cursor: [number, number] = [0, 0];
  private saved: [number, number] = [0, 0];
  overflowed = false;

  constructor(cols: number, rows: number, cell: [number, number]) {
    this.cols = cols;
    this.rows = rows;
    this.cell = [Math.max(1, cell[0]), Math.max(1, cell[1])];
    this.cells = Array.from({ length: cols * rows }, () => ({ text: "" }));
    this.layer = raster(cols * this.cell[0], rows * this.cell[1], [0, 0, 0, 0]);
  }

  static replay(cols: number, rows: number, cell: [number, number], raw: string): Screen {
    const s = new Screen(cols, rows, cell);
    s.feed(raw);
    return s;
  }

  private index(row: number, col: number): number | null {
    return row >= 0 && col >= 0 && row < this.rows && col < this.cols ? row * this.cols + col : null;
  }

  private clearPixels(row: number, col: number): void {
    const [cw, ch] = this.cell;
    for (let y = row * ch; y < (row + 1) * ch; y++) {
      for (let x = col * cw; x < (col + 1) * cw; x++) {
        this.layer.data.fill(0, (y * this.layer.width + x) * 4, (y * this.layer.width + x) * 4 + 4);
      }
    }
  }

  private erase(row: number, col: number): void {
    const i = this.index(row, col);
    if (i !== null) {
      this.cells[i] = { text: "" };
      this.clearPixels(row, col);
    }
  }

  private lay(image: Raster): void {
    const [cw, ch] = this.cell;
    const x0 = this.cursor[1] * cw;
    const y0 = this.cursor[0] * ch;
    if (y0 + image.height > this.layer.height) {
      this.overflowed = true;
    }
    for (let y = 0; y < image.height; y++) {
      for (let x = 0; x < image.width; x++) {
        const from = (y * image.width + x) * 4;
        const sx = x0 + x;
        const sy = y0 + y;
        if ((image.data[from + 3] ?? 0) !== 0 && sx < this.layer.width && sy < this.layer.height) {
          this.layer.data.set(image.data.subarray(from, from + 4), (sy * this.layer.width + sx) * 4);
        }
      }
    }
  }

  private print(c: string): void {
    const width = strWidth(c);
    const [row, col] = this.cursor;
    if (width === 0) {
      const i = this.index(row, col - 1);
      if (i !== null) {
        this.cells[i] = { text: (this.cells[i]?.text ?? "") + c };
      }
      return;
    }
    const i = this.index(row, col);
    if (i !== null) {
      this.cells[i] = { text: c };
      this.clearPixels(row, col);
      for (let extra = 1; extra < width; extra++) {
        this.erase(row, col + extra);
      }
    }
    this.cursor[1] = Math.min(col + width, this.cols);
  }

  private csi(params: string, final: string): void {
    if (/^[?><=]/u.test(params)) {
      return;
    }
    const numbers = params.split(";").map((p) => Number(p.split(":")[0] ?? "") || 0);
    const n = (i: number, d: number): number => {
      const v = numbers[i] ?? 0;
      return v === 0 ? d : v;
    };
    const [row, col] = this.cursor;
    switch (final) {
      case "H":
      case "f":
        this.cursor = [Math.min(n(0, 1) - 1, this.rows - 1), Math.min(n(1, 1) - 1, this.cols - 1)];
        break;
      case "A":
        this.cursor[0] = Math.max(0, row - n(0, 1));
        break;
      case "B":
        this.cursor[0] = Math.min(row + n(0, 1), this.rows - 1);
        break;
      case "C":
        this.cursor[1] = Math.min(col + n(0, 1), this.cols - 1);
        break;
      case "D":
        this.cursor[1] = Math.max(0, col - n(0, 1));
        break;
      case "G":
        this.cursor[1] = Math.min(n(0, 1) - 1, this.cols - 1);
        break;
      case "X":
        for (let c = col; c < Math.min(col + n(0, 1), this.cols); c++) {
          this.erase(row, c);
        }
        break;
      case "K": {
        const mode = numbers[0] ?? 0;
        const [from, to] = mode === 1 ? [0, col + 1] : mode === 2 ? [0, this.cols] : [col, this.cols];
        for (let c = from; c < to; c++) {
          this.erase(row, c);
        }
        break;
      }
      case "J":
        if (numbers[0] === 2 || numbers[0] === 3) {
          for (let r = 0; r < this.rows; r++) {
            for (let c = 0; c < this.cols; c++) {
              this.erase(r, c);
            }
          }
        }
        break;
      case "s":
        this.saved = [row, col];
        break;
      case "u":
        this.cursor = [this.saved[0], this.saved[1]];
        break;
      default:
        break;
    }
  }

  private finishImage(p: Pending): void {
    let bytes: Uint8Array = Buffer.from(p.payload, "base64");
    if (p.keys.get("o") === "z") {
      bytes = new Uint8Array(inflateSync(bytes));
    }
    const f = p.keys.get("f") ?? "32";
    if (f === "100") {
      const d = decode(bytes);
      if (d.ok) {
        this.images.set(p.id, d.data);
      }
      return;
    }
    const w = Number(p.keys.get("s") ?? "0");
    const h = Number(p.keys.get("v") ?? "0");
    const img = raster(w, h, [0, 0, 0, 0]);
    const step = f === "24" ? 3 : 4;
    for (let i = 0; i < w * h; i++) {
      img.data.set([bytes[i * step] ?? 0, bytes[i * step + 1] ?? 0, bytes[i * step + 2] ?? 0, step === 4 ? (bytes[i * step + 3] ?? 0) : 255], i * 4);
    }
    this.images.set(p.id, img);
  }

  private place(keys: Map<string, string>, id: number): void {
    const img = this.images.get(id);
    const [cw, ch] = this.cell;
    const w = Number(keys.get("w") ?? String(img?.width ?? 0));
    const h = Number(keys.get("h") ?? String(img?.height ?? 0));
    const c = Number(keys.get("c") ?? String(Math.ceil(w / cw)));
    const r = Number(keys.get("r") ?? String(Math.ceil(h / ch)));
    if (this.cursor[0] + r > this.rows) {
      this.overflowed = true;
    }
    const placement: Placement = { row: this.cursor[0], col: this.cursor[1], c, r, x: Number(keys.get("x") ?? "0"), y: Number(keys.get("y") ?? "0"), w, h, id };
    this.placements.set(`${id}:${keys.get("p") ?? "0"}`, placement);
  }

  private kitty(body: string): void {
    const semi = body.indexOf(";");
    const keys = keysOf(semi === -1 ? body : body.slice(0, semi));
    const payload = semi === -1 ? "" : body.slice(semi + 1);
    const a = keys.get("a") ?? "t";
    if (this.pending !== null && !keys.has("a")) {
      this.pending.payload += payload;
      if (keys.get("m") !== "1") {
        const p = this.pending;
        this.pending = null;
        this.finishImage(p);
        if (p.keys.get("a") === "T") {
          this.place(p.keys, p.id);
        }
      }
      return;
    }
    const id = Number(keys.get("i") ?? "0");
    if (a === "t" || a === "T") {
      const p: Pending = { id, keys, payload };
      if (keys.get("m") === "1") {
        this.pending = p;
      } else {
        this.finishImage(p);
        if (a === "T") {
          this.place(keys, id);
        }
      }
    } else if (a === "p") {
      this.place(keys, id);
    } else if (a === "d") {
      const d = keys.get("d") ?? "a";
      if (d === "a" || d === "A") {
        this.placements.clear();
      } else if (d === "i" || d === "I") {
        const p = keys.get("p");
        for (const key of [...this.placements.keys()]) {
          if (key === `${id}:${p ?? "0"}` || (p === undefined && key.startsWith(`${id}:`))) {
            this.placements.delete(key);
          }
        }
      }
    }
  }

  feed(raw: string): void {
    let at = 0;
    while (at < raw.length) {
      const c = raw[at] ?? "";
      if (c === "\x1b") {
        const next = raw[at + 1];
        if (next === undefined) {
          break;
        }
        if (next === "[") {
          let end = at + 2;
          while (end < raw.length && !/[\x40-\x7e]/u.test(raw[end] ?? "")) {
            end++;
          }
          const params = raw.slice(at + 2, end);
          if (end < raw.length && !/[\x20-\x2f]/u.test(params)) {
            this.csi(params, raw[end] ?? "");
          }
          at = end + 1;
        } else if (next === "]") {
          const [body, end] = stringUntil(raw, at + 2, true);
          if (body.startsWith("1337;File=")) {
            const colon = body.indexOf(":");
            const d = colon === -1 ? null : decode(Buffer.from(body.slice(colon + 1).replace(/\s+/gu, ""), "base64"));
            if (d !== null && d.ok) {
              this.lay(d.data);
            }
          }
          at = end;
        } else if (next === "P") {
          const [body, end] = stringUntil(raw, at + 2, false);
          const q = body.indexOf("q");
          if (q !== -1 && /^[\d;]*$/u.test(body.slice(0, q))) {
            const image = decodeSixel(body.slice(q + 1));
            if (image !== null) {
              this.lay(image);
            }
          }
          at = end;
        } else if (next === "_") {
          const [body, end] = stringUntil(raw, at + 2, false);
          if (body.startsWith("G")) {
            this.kitty(body.slice(1));
          }
          at = end;
        } else if (next === "7") {
          this.saved = [this.cursor[0], this.cursor[1]];
          at += 2;
        } else if (next === "8") {
          this.cursor = [this.saved[0], this.saved[1]];
          at += 2;
        } else {
          at += next === "(" || next === ")" ? 3 : 2;
        }
      } else if (c === "\r") {
        this.cursor[1] = 0;
        at++;
      } else if (c === "\n") {
        this.cursor[0] = Math.min(this.cursor[0] + 1, this.rows - 1);
        at++;
      } else if (c === "\b") {
        this.cursor[1] = Math.max(0, this.cursor[1] - 1);
        at++;
      } else if (c.charCodeAt(0) < 0x20 || c === "\x7f") {
        at++;
      } else {
        const cp = raw.codePointAt(at) ?? 0;
        const ch = String.fromCodePoint(cp);
        this.print(ch);
        at += ch.length;
      }
    }
  }

  rowText(row: number): string {
    let out = "";
    for (let col = 0; col < this.cols; col++) {
      const t = this.cells[row * this.cols + col]?.text ?? "";
      out += t === "" ? " " : t;
    }
    return out.trimEnd();
  }

  text(): string {
    return Array.from({ length: this.rows }, (_, r) => this.rowText(r)).join("\n");
  }

  pixels(): Raster {
    const out: Raster = { width: this.layer.width, height: this.layer.height, data: this.layer.data.slice() };
    const [cw, ch] = this.cell;
    for (const p of this.placements.values()) {
      const img = this.images.get(p.id);
      if (img === undefined || p.c <= 0 || p.r <= 0) {
        continue;
      }
      const bw = p.c * cw;
      const bh = p.r * ch;
      for (let y = 0; y < bh; y++) {
        for (let x = 0; x < bw; x++) {
          const sx = p.x + Math.floor((x * p.w) / bw);
          const sy = p.y + Math.floor((y * p.h) / bh);
          const dx = p.col * cw + x;
          const dy = p.row * ch + y;
          if (sx < img.width && sy < img.height && dx < out.width && dy < out.height) {
            const from = (sy * img.width + sx) * 4;
            if ((img.data[from + 3] ?? 0) !== 0) {
              out.data.set(img.data.subarray(from, from + 4), (dy * out.width + dx) * 4);
            }
          }
        }
      }
    }
    return out;
  }

  pictureRows(): number[] {
    const px = this.pixels();
    const ch = this.cell[1];
    const rows: number[] = [];
    for (let row = 0; row < this.rows; row++) {
      let lit = false;
      for (let y = row * ch; y < (row + 1) * ch && !lit; y++) {
        for (let x = 0; x < px.width && !lit; x++) {
          lit = (px.data[(y * px.width + x) * 4 + 3] ?? 0) !== 0;
        }
      }
      if (lit) {
        rows.push(row);
      }
    }
    return rows;
  }

  pictureInRows(from: number, to: number): Raster | null {
    const px = this.pixels();
    const ch = this.cell[1];
    const y0 = from * ch;
    const y1 = Math.min(to, this.rows) * ch;
    const cols: number[] = [];
    for (let x = 0; x < px.width; x++) {
      for (let y = y0; y < y1; y++) {
        if ((px.data[(y * px.width + x) * 4 + 3] ?? 0) !== 0) {
          cols.push(x);
          break;
        }
      }
    }
    const x0 = cols[0];
    const x1 = cols.at(-1);
    return x0 === undefined || x1 === undefined ? null : crop(px, x0, y0, x1 + 1 - x0, y1 - y0);
  }
}
