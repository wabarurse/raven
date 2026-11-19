import { attachmentPosition, embedKind, embedsIn, MIN_EMBED_PX, parseEmbedAlt, type Embed } from "../../core/attachments";
import { strWidth } from "../../core/text";
import type { Answer, Graphics, Info } from "./graphics";
import { pageSize, sourceKey } from "./graphics";
import type { AttachState } from "./state";

export const MAX_ROWS = 20;
export const LEAST_MAX_ROWS = 6;
export const PDF_ROWS = 10;
export const READING_PDF = "reading the pdf\u2026";
export const VIDEO_HINT = "video \u00b7 alt-o opens it in the system player";
export const PDF_PICTURE_HINT = "\u23ce open \u00b7 alt-pgdn / alt-pgup turn the page";
export const PDF_HINT = "alt-pgdn / alt-pgup turn the page \u00b7 alt-o opens the reader";
export const INLINE_MAX_ROWS = 24;

type Known = { t: "image"; w: number; h: number } | { t: "pdf"; size: [number, number] | null } | { t: "video"; size: [number, number] | null } | { t: "failed" };

export type Block = { cols: number; rows: number; picture: number };

const NONE: Block = { cols: 0, rows: 0, picture: 0 };

function divCeil(a: number, b: number): number {
  return Math.ceil(a / Math.max(1, b));
}

function clamp(n: number, lo: number, hi: number): number {
  return Math.min(Math.max(n, lo), hi);
}

export class Sizer {
  private graphics: Graphics;
  private cell: [number, number];
  private known = new Map<string, Known>();
  private maxRows = MAX_ROWS;
  private cap = INLINE_MAX_ROWS;

  constructor(graphics: Graphics, cell: [number, number]) {
    this.graphics = graphics;
    this.cell = cell;
  }

  setTextRows(rows: number): boolean {
    const most = Math.max(rows - 2, LEAST_MAX_ROWS);
    const changed = this.maxRows !== most;
    this.maxRows = most;
    return changed;
  }

  setCap(rows: number): boolean {
    const v = Math.max(1, rows);
    const changed = this.cap !== v;
    this.cap = v;
    return changed;
  }

  setGraphics(graphics: Graphics, cell: [number, number]): void {
    this.graphics = graphics;
    this.cell = [Math.max(1, cell[0]), Math.max(1, cell[1])];
  }

  learn(src: string, info: Answer<Info>): void {
    let known: Known;
    if (!info.ok) {
      known = { t: "failed" };
    } else if (info.data.t === "image") {
      known = { t: "image", w: info.data.width, h: info.data.height };
    } else if (info.data.t === "pdf") {
      known = { t: "pdf", size: pageSize(info.data.pdf, 1) };
    } else {
      known = { t: "video", size: info.data.thumbnail };
    }
    this.known.set(src, known);
  }

  forgetFailures(): void {
    for (const [k, v] of [...this.known]) {
      if (v.t === "failed") {
        this.known.delete(k);
      }
    }
  }

  rows(line: string, width: number): number {
    const e = embedsIn(line)[0];
    return e === undefined ? 0 : this.block(e, width).rows;
  }

  block(embed: Embed, width: number): Block {
    if (this.graphics === "off" || width === 0) {
      return NONE;
    }
    const [cw, ch] = this.cell;
    const alt = parseEmbedAlt(embed.alt);
    const most = Math.max(1, Math.min(this.maxRows, this.cap));
    const cols = alt.width === null ? width : clamp(divCeil(alt.width, cw), Math.min(4, width), width);
    const pictureRows = (w: number, h: number): number => {
      const rows = alt.height === null ? divCeil(cols * cw * Math.max(1, h), Math.max(1, w) * ch) : divCeil(alt.height, ch);
      return clamp(rows, 1, most);
    };
    const known = this.known.get(sourceKey(embed.src)) ?? null;
    const one: Block = { cols, rows: 1, picture: 0 };
    const kind = embedKind(embed);
    if (known !== null && known.t === "failed") {
      return one;
    }
    if (kind === "image") {
      if (known !== null && known.t === "image") {
        const rows = pictureRows(known.w, known.h);
        return { cols, rows, picture: rows };
      }
      return { cols, rows: 0, picture: 0 };
    }
    if (kind === "pdf" && known !== null && known.t === "pdf") {
      if (known.size !== null) {
        const [w, h] = known.size;
        const pc = alt.width === null ? Math.max(Math.floor(width / 2), Math.min(4, width)) : cols;
        const raw = alt.height === null ? divCeil(pc * cw * Math.max(1, h), Math.max(1, w) * ch) : divCeil(alt.height, ch);
        const rows = clamp(raw, 1, most);
        return { cols: pc, rows, picture: rows };
      }
      const rows = alt.height === null ? PDF_ROWS : divCeil(alt.height, ch);
      return { cols, rows: clamp(rows, 3, Math.max(3, most)), picture: 0 };
    }
    if (kind === "video" && known !== null && known.t === "video" && known.size !== null) {
      const rows = pictureRows(known.size[0], known.size[1]);
      return { cols, rows: rows + 1, picture: rows };
    }
    return one;
  }
}

export function resized(embed: Embed, wider: boolean, fullPx: number, cellPx: number): [number, number | null] | null {
  const alt = parseEmbedAlt(embed.alt);
  const cell = Math.max(1, cellPx);
  const full = Math.max(fullPx, cell);
  const current = Math.min(alt.width ?? full, full);
  const step = Math.max(Math.floor(Math.floor(full / 10) / cell) * cell, 2 * cell);
  const least = Math.min(Math.max(MIN_EMBED_PX, 4 * cell), full);
  const next = wider ? Math.min(current + step, full) : Math.max(current - step, least);
  return next !== current || (alt.width === null && !wider) ? [next, alt.height] : null;
}

function splitInclusive(line: string): string[] {
  const out: string[] = [];
  let word = "";
  for (const c of line) {
    word += c;
    if (c === " ") {
      out.push(word);
      word = "";
    }
  }
  if (word !== "") {
    out.push(word);
  }
  return out;
}

export function wrapped(text: string, widthIn: number): [number, string][] {
  const width = Math.max(1, widthIn);
  const rows: [number, string][] = [];
  text.split("\n").forEach((line, index) => {
    let row = "";
    let used = 0;
    for (const word of splitInclusive(line)) {
      const cells = strWidth(word);
      if (used + cells > width && used > 0) {
        rows.push([index, row.trimEnd()]);
        row = "";
        used = 0;
      }
      if (cells > width) {
        for (const c of word) {
          const w = strWidth(c);
          if (used + w > width) {
            rows.push([index, row]);
            row = "";
            used = 0;
          }
          row += c;
          used += w;
        }
      } else {
        row += word;
        used += cells;
      }
    }
    rows.push([index, row.trimEnd()]);
  });
  return rows;
}

export function shownPage(attach: AttachState, embed: Embed, src: string, pages: number): number {
  const linked = Math.max(1, attachmentPosition(embed.src).page);
  return clamp(attach.pdfPages.get(src) ?? linked, 1, Math.max(1, pages));
}
