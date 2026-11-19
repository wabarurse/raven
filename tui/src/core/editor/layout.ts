import { charLen } from "../rope";
import { graphemeWidth, graphemes } from "../graphemes";
import { strWidth } from "../text";
import { F, faceEq, glyphEq, glyphText, type Face, type Glyph, type Rgb, type Span } from "./inline";
import type { LineKind } from "./scan";
import { TAB_WIDTH, wrapLineHanging } from "./wrap";

export type Form = "source" | "revealed" | "rendered";

export type Seg = {
  start: number;
  end: number;
  x: number;
  width: number;
  text: string;
  face: Face;
  unit: boolean;
  glyph: Glyph | null;
};

export type LayoutRow = { first: number; last: number; start: number; end: number; lead: number; virt: boolean; rule: boolean };

export type RowSpec = { segs: Seg[]; virt: boolean; rule: boolean; lead: number };

export type TableMark = { widths: number[]; focus: [number, number] | null; role: [number, boolean] };

export type Fill = "none" | "code" | "rule";

export type EmbedBlock = { note: string | null; head: number };

export type CellBox = { x: number; width: number; start: number; end: number };

export const TABLE_HEADER = 0;
export const TABLE_SEPARATOR = 1;
export const TABLE_BODY = 2;

type Piece = { dStart: number; dEnd: number; sStart: number; sEnd: number; face: Face; glyph: Glyph | null; unit: boolean };

export type LinkDecor = {
  start: number;
  end: number;
  text: [number, number];
  label: string | null;
  badge: [string, Rgb] | null;
  missing: boolean;
};

export type LineInfo = {
  kind: LineKind;
  spans: Span[];
  prefix: number;
  lang: string | null;
  links: LinkDecor[];
  embedRows: number;
  scale: number;
};

function cells(g: string, col: number): number {
  return g === "\t" ? TAB_WIDTH - (col % TAB_WIDTH) : graphemeWidth(g);
}

function withBits(f: Face, bits: number): Face {
  return { ...f, bits: f.bits | bits };
}

export class Layout {
  form: Form;
  len: number;
  segs: Seg[] = [];
  rows: LayoutRow[] = [];
  fill: Fill = "none";
  badge: string | null = null;
  leadText = "";
  atomic: [number, number] | null = null;
  table: TableMark | null = null;
  block = false;
  cells: CellBox[] = [];
  embedRows = 0;
  embed: EmbedBlock | null = null;
  scale = 1;

  constructor(form: Form, len: number) {
    this.form = form;
    this.len = len;
  }

  static build(text: string, info: LineInfo, form: Form, width: number): Layout {
    const chars = Array.from(text);
    const len = chars.length;
    const rendered = form === "rendered";
    const k = info.kind.t;
    const isFence = k === "fenceOpen" || k === "fenceBody" || k === "fenceClose";
    const layout = new Layout(form, len);
    layout.fill = isFence ? "code" : "none";
    if (k === "fenceOpen" && form !== "source" && info.lang !== null && info.lang !== "") {
      layout.badge = info.lang;
    }
    const pieces: Piece[] = [];
    let display = "";
    let d = 0;
    for (const span of info.spans) {
      const decor = info.links.find((l) => l.start <= span.start && span.start < l.end);
      const missing = decor !== undefined && decor.missing ? F.MISSING : 0;
      if (rendered && decor !== undefined) {
        if (span.start === decor.start && decor.badge !== null) {
          const [tag, color] = decor.badge;
          const count = charLen(tag) + 1;
          display += `${tag} `;
          pieces.push({ dStart: d, dEnd: d + count, sStart: span.start, sEnd: span.start, face: { bits: F.BADGE, heading: 0, color }, glyph: null, unit: true });
          d += count;
        }
        if (decor.label !== null && span.role.t === "text" && decor.text[0] <= span.start && span.start < decor.text[1]) {
          if (span.start === decor.text[0]) {
            const count = charLen(decor.label);
            display += decor.label;
            pieces.push({ dStart: d, dEnd: d + count, sStart: decor.text[0], sEnd: decor.text[1], face: withBits(span.face, missing), glyph: null, unit: true });
            d += count;
          }
          continue;
        }
      }
      let glyph: Glyph | null = null;
      if (span.role.t === "mark") {
        if (rendered) {
          continue;
        }
      } else if (span.role.t === "glyph") {
        if (form === "rendered" || (form === "revealed" && span.role.glyph.t === "checkbox")) {
          glyph = span.role.glyph;
        }
      }
      if (glyph !== null) {
        if (glyph.t === "rule") {
          layout.fill = "rule";
        }
        if (form === "revealed") {
          layout.atomic = [span.start, span.end];
        }
        const shown = glyphText(glyph);
        const count = charLen(shown);
        display += shown;
        pieces.push({ dStart: d, dEnd: d + count, sStart: span.start, sEnd: span.end, face: span.face, glyph, unit: true });
        d += count;
        continue;
      }
      let face = span.role.t === "glyph" && span.role.glyph.t !== "bullet" ? withBits(span.face, F.MARK) : span.face;
      face = withBits(face, missing);
      const count = span.end - span.start;
      display += chars.slice(span.start, span.end).join("");
      const last = pieces[pieces.length - 1];
      if (last !== undefined && !last.unit && faceEq(last.face, face) && last.sEnd === span.start) {
        last.dEnd += count;
        last.sEnd = span.end;
      } else {
        pieces.push({ dStart: d, dEnd: d + count, sStart: span.start, sEnd: span.end, face, glyph: null, unit: false });
      }
      d += count;
    }
    let hang = 0;
    let leadText = "";
    if (info.prefix > 0) {
      const prefix = info.prefix;
      for (const piece of pieces) {
        if (piece.sStart >= prefix) {
          break;
        }
        if (piece.glyph !== null) {
          const shown = glyphText(piece.glyph);
          hang += strWidth(shown);
          leadText += piece.glyph.t === "quoteBar" ? shown : " ";
          continue;
        }
        const take = Math.min(piece.sEnd, prefix) - piece.sStart;
        const slice = chars.slice(piece.sStart, piece.sStart + take).join("");
        for (const g of graphemes(slice)) {
          const w = cells(g, hang);
          hang += w;
          if (g === ">" && k === "quote") {
            leadText += glyphText({ t: "quoteBar" });
          } else {
            leadText += " ".repeat(w);
          }
        }
      }
      if (hang * 2 > width) {
        hang = 0;
        leadText = "";
      }
    }
    layout.leadText = leadText;
    const wrapped = wrapLineHanging(display, width, hang);
    const dChars = display === text ? chars : Array.from(display);
    const dSlice = (from: number, to: number): string => dChars.slice(from, to).join("");
    let pieceAt = 0;
    wrapped.forEach((row, index) => {
      const lead = index === 0 ? 0 : hang;
      const first = layout.segs.length;
      const colRef = { col: 0 };
      let rowStart: number | null = null;
      while (pieceAt < pieces.length && (pieces[pieceAt]?.dStart ?? 0) < row.end) {
        const piece = pieces[pieceAt];
        if (piece === undefined) {
          break;
        }
        const from = Math.max(piece.dStart, row.start);
        const to = Math.min(piece.dEnd, row.end);
        if (to > from || piece.dStart === piece.dEnd) {
          const sFrom = piece.sStart + (piece.unit ? 0 : from - piece.dStart);
          if (rowStart === null) {
            rowStart = sFrom;
          }
          if (piece.unit) {
            const shown = dSlice(from, to);
            const w = strWidth(shown);
            layout.segs.push({ start: piece.sStart, end: piece.sEnd, x: lead + colRef.col, width: w, text: shown, face: piece.face, unit: true, glyph: piece.glyph });
            colRef.col += w;
          } else {
            pushPlain(layout.segs, dSlice(from, to), sFrom, piece.face, lead, colRef);
          }
        }
        if (piece.dEnd > row.end) {
          break;
        }
        pieceAt += 1;
      }
      const start = index === 0 ? 0 : (rowStart ?? len);
      const previous = layout.rows[layout.rows.length - 1];
      if (previous !== undefined) {
        previous.end = start;
      }
      layout.rows.push({ first, last: layout.segs.length, start, end: len, lead, virt: false, rule: false });
    });
    if (info.scale > 1 && form !== "source" && layout.rows.length === 1 && !isFence) {
      const natural = layout.rowWidth(0);
      let scale: number | null = null;
      for (let s = info.scale; s >= 2; s--) {
        if (natural * s <= width) {
          scale = s;
          break;
        }
      }
      if (scale !== null) {
        for (const seg of layout.segs) {
          seg.x *= scale;
          seg.width *= scale;
        }
        layout.scale = scale;
        const at = layout.segs.length;
        for (let i = 1; i < scale; i++) {
          layout.rows.push({ first: at, last: at, start: len, end: len, lead: 0, virt: true, rule: false });
        }
      }
    }
    if (k === "heading" && info.kind.t === "heading" && info.kind.level === 1 && form !== "source") {
      const at = layout.segs.length;
      layout.rows.push({ first: at, last: at, start: len, end: len, lead: 0, virt: true, rule: true });
    }
    if (form !== "source") {
      const at = layout.segs.length;
      for (let i = 0; i < info.embedRows; i++) {
        layout.rows.push({ first: at, last: at, start: len, end: len, lead: 0, virt: true, rule: false });
      }
      layout.embedRows = info.embedRows;
    }
    return layout;
  }

  static assemble(form: Form, len: number, leadText: string, rows: RowSpec[]): Layout {
    const layout = new Layout(form, len);
    layout.leadText = leadText;
    for (const row of rows) {
      layout.pushRow(row);
    }
    return layout;
  }

  private pushRow(row: RowSpec): void {
    const first = this.segs.length;
    this.segs.push(...row.segs);
    const start = row.virt ? this.len : 0;
    const end = this.len;
    this.rows.push({ first, last: this.segs.length, start, end, lead: row.lead, virt: row.virt, rule: row.rule });
  }

  pushSpec(row: RowSpec): void {
    this.pushRow(row);
  }

  pushVirtual(segs: Seg[], rule: boolean): void {
    this.pushRow({ segs, virt: true, rule, lead: 0 });
  }

  embedRow(row: number): number | null {
    const first = this.rows.length - this.embedRows;
    return row >= first ? row - first : null;
  }

  row(row: number): LayoutRow {
    return this.rows[row] ?? { first: 0, last: 0, start: this.len, end: this.len, lead: 0, virt: true, rule: false };
  }

  rowSegs(row: number): Seg[] {
    const r = this.row(row);
    return this.segs.slice(r.first, r.last);
  }

  private textRows(): [number, number] {
    let first = this.rows.findIndex((r) => !r.virt);
    if (first < 0) {
      first = 0;
    }
    let count = 0;
    for (let i = first; i < this.rows.length && !(this.rows[i]?.virt ?? true); i++) {
      count++;
    }
    return [first, count];
  }

  rowOf(at: number, stickEnd: boolean): number {
    if (this.table !== null) {
      return this.tableRowOf(at);
    }
    const [first, count] = this.textRows();
    let row = 0;
    for (let i = count - 1; i >= 0; i--) {
      if ((this.rows[first + i]?.start ?? 0) <= at) {
        row = i;
        break;
      }
    }
    if (stickEnd && row > 0 && this.rows[first + row]?.start === at) {
      row -= 1;
    }
    return first + row;
  }

  colOf(row: number, at: number): number {
    if (this.cells.length > 0) {
      const cell = this.cellOfOffset(at);
      const box = this.cells[cell];
      if (box !== undefined) {
        const a = Math.min(Math.max(at, box.start), box.end);
        return Layout.colIn(this.cellSegs(row, cell), box.x, a, 1);
      }
    }
    return Layout.colIn(this.rowSegs(row), this.row(row).lead, at, Math.max(1, this.scale));
  }

  private static colIn(segs: Seg[], lead: number, at: number, scale: number): number {
    let col = lead;
    for (const seg of segs) {
      if (at <= seg.start) {
        return seg.x;
      }
      if (at < seg.end) {
        if (seg.unit) {
          return seg.x;
        }
        let pos = seg.start;
        let c = seg.x;
        for (const g of graphemes(seg.text)) {
          if (pos >= at) {
            break;
          }
          c += graphemeWidth(g) * scale;
          pos += charLen(g);
        }
        return c;
      }
      col = seg.x + seg.width;
    }
    return col;
  }

  rowWidth(row: number): number {
    const segs = this.rowSegs(row);
    const last = segs[segs.length - 1];
    return last === undefined ? this.row(row).lead : last.x + last.width;
  }

  offsetAt(row: number, col: number): [number, Seg | null] {
    const info = this.row(row);
    if (info.virt) {
      return [this.len, null];
    }
    if (this.cells.length > 0) {
      const cell = this.cellOfCol(col);
      const segs = this.cellSegs(row, cell);
      const next = this.rows[row + 1];
      const last = next === undefined || next.virt || this.cellSegs(row + 1, cell).length === 0;
      const lastSeg = segs[segs.length - 1];
      const end = lastSeg !== undefined && !last ? lastSeg.end : (this.cells[cell]?.end ?? this.len);
      return Layout.offsetIn(segs, col, 1) ?? [end, null];
    }
    return Layout.offsetIn(this.rowSegs(row), col, Math.max(1, this.scale)) ?? [info.end, null];
  }

  private static offsetIn(segs: Seg[], col: number, scale: number): [number, Seg | null] | null {
    for (const seg of segs) {
      const x = seg.x;
      const w = seg.width;
      if (col >= x + Math.max(1, w)) {
        continue;
      }
      if (col < x) {
        return [seg.start, null];
      }
      if (seg.unit) {
        const past = w > 1 && col >= x + Math.ceil(w / 2);
        return [past ? seg.end : seg.start, seg];
      }
      let at = x;
      let pos = seg.start;
      for (const g of graphemes(seg.text)) {
        const gw = graphemeWidth(g) * scale;
        const n = charLen(g);
        if (col < at + Math.max(1, gw)) {
          const past = gw > 1 && col >= at + Math.ceil(gw / 2);
          return [past ? pos + n : pos, seg];
        }
        at += gw;
        pos += n;
      }
      return [seg.end, seg];
    }
    return null;
  }

  rowFirst(row: number): number {
    const segs = this.rowSegs(row);
    const first = segs[0];
    const r = this.row(row);
    return first === undefined ? r.start : Math.max(first.start, r.start);
  }

  rowText(row: number): string {
    const info = this.row(row);
    if (this.table !== null) {
      return this.tableRowText(row);
    }
    if (info.rule) {
      return glyphText({ t: "rule" });
    }
    let text = "";
    if (info.lead > 0) {
      text += this.leadText;
    }
    for (const seg of this.rowSegs(row)) {
      text += seg.text;
    }
    return text;
  }

  static tableLine(form: Form, len: number, mark: TableMark, cellSpecs: CellSpec[]): Layout {
    const layout = new Layout(form, len);
    const border = (): void => {
      const at = layout.segs.length;
      layout.rows.push({ first: at, last: at, start: len, end: len, lead: 0, virt: true, rule: false });
    };
    const [role, last] = mark.role;
    if (role !== TABLE_BODY) {
      border();
    }
    if (role !== TABLE_SEPARATOR) {
      let x = 2;
      cellSpecs.forEach((cell, i) => {
        const width = mark.widths[i];
        if (width === undefined) {
          return;
        }
        layout.cells.push({ x, width, start: cell.start, end: cell.end });
        x += width + 3;
      });
      const rows = cellSpecs.map(cellRows);
      const height = Math.max(1, ...rows.map((r) => r.length));
      for (let row = 0; row < height; row++) {
        const first = layout.segs.length;
        cellSpecs.forEach((cell, i) => {
          const place = layout.cells[i];
          const r = rows[i]?.[row];
          if (place === undefined || r === undefined) {
            return;
          }
          const [part, partRow, at] = r;
          const spare = Math.max(0, place.width - part.rowWidth(partRow));
          const shift = place.x + (cell.align === 1 ? Math.floor(spare / 2) : cell.align === 2 ? spare : 0);
          for (const seg of part.rowSegs(partRow)) {
            layout.segs.push({ ...seg, start: seg.start + cell.start + at, end: seg.end + cell.start + at, x: seg.x + shift });
          }
        });
        layout.rows.push({ first, last: layout.segs.length, start: 0, end: len, lead: 0, virt: false, rule: false });
      }
    }
    if (last) {
      border();
    }
    layout.table = mark;
    return layout;
  }

  cellOfOffset(at: number): number {
    for (let i = this.cells.length - 1; i >= 0; i--) {
      if ((this.cells[i]?.start ?? 0) <= at) {
        return i;
      }
    }
    return 0;
  }

  private cellOfCol(col: number): number {
    for (let i = this.cells.length - 1; i >= 0; i--) {
      if ((this.cells[i]?.x ?? 0) <= col + 2) {
        return i;
      }
    }
    return 0;
  }

  cellSegs(row: number, cell: number): Seg[] {
    const segs = this.rowSegs(row);
    const place = this.cells[cell];
    if (place === undefined) {
      return [];
    }
    const inside = (seg: Seg): boolean => seg.x >= place.x && seg.x < place.x + place.width + 2;
    const first = segs.findIndex(inside);
    if (first < 0) {
      return [];
    }
    let count = 0;
    for (const seg of segs.slice(first)) {
      if (!inside(seg)) {
        break;
      }
      count++;
    }
    return segs.slice(first, first + count);
  }

  cellRows(cell: number): [number, number] {
    let first = this.rows.findIndex((r) => !r.virt);
    if (first < 0) {
      first = 0;
    }
    let last = first;
    for (let row = first + 1; row < this.rows.length; row++) {
      if (this.row(row).virt || this.cellSegs(row, cell).length === 0) {
        break;
      }
      last = row;
    }
    return [first, last];
  }

  cellHit(row: number, cell: number, colIn: number): number {
    const place = this.cells[cell];
    if (place === undefined) {
      return this.len;
    }
    const segs = this.cellSegs(row, cell);
    const [, last] = this.cellRows(cell);
    const lastSeg = segs[segs.length - 1];
    const end = lastSeg !== undefined && row < last ? lastSeg.end : place.end;
    const col = Math.max(colIn, place.x);
    const hit = Layout.offsetIn(segs, col, 1);
    return hit === null ? end : hit[0];
  }

  isBottomBorder(row: number): boolean {
    return this.table !== null && this.table.role[1] && this.row(row).virt && row > 0 && row + 1 === this.rows.length;
  }

  private tableRowOf(at: number): number {
    let first = this.rows.findIndex((r) => !r.virt);
    if (first < 0) {
      first = 0;
    }
    if (this.cells.length === 0) {
      return first;
    }
    const cell = this.cellOfOffset(at);
    let found = first;
    for (let row = first; row < this.rows.length; row++) {
      if (this.row(row).virt) {
        break;
      }
      const seg = this.cellSegs(row, cell)[0];
      if (seg !== undefined && seg.start <= at) {
        found = row;
      }
    }
    return found;
  }

  private tableRowText(row: number): string {
    const mark = this.table;
    if (mark === null) {
      return "";
    }
    let text = "";
    if (this.row(row).virt) {
      const [role] = mark.role;
      const [left, joint, right] = role === TABLE_HEADER ? ["┌", "┬", "┐"] : role === TABLE_SEPARATOR && row === 0 ? ["├", "┼", "┤"] : ["└", "┴", "┘"];
      text += left;
      mark.widths.forEach((w, i) => {
        if (i > 0) {
          text += joint;
        }
        text += "─".repeat(w + 2);
      });
      return text + right;
    }
    let col = 0;
    mark.widths.forEach((w, index) => {
      text += "│ ";
      col += 2;
      const end = col + w + 1;
      for (const seg of this.cellSegs(row, index)) {
        text += " ".repeat(Math.max(0, seg.x - col));
        text += seg.text;
        col = Math.max(col, seg.x) + seg.width;
      }
      text += " ".repeat(Math.max(0, end - col));
      col = end;
    });
    return text + "│";
  }
}

export type CellSpec = { start: number; end: number; parts: Array<[number, Layout]>; align: number };

function cellRows(cell: CellSpec): Array<[Layout, number, number]> {
  const out: Array<[Layout, number, number]> = [];
  for (const [at, layout] of cell.parts) {
    for (let row = 0; row < layout.rows.length && !(layout.rows[row]?.virt ?? true); row++) {
      out.push([layout, row, at]);
    }
  }
  return out;
}

function pushPlain(segs: Seg[], text: string, startIn: number, face: Face, lead: number, colRef: { col: number }): void {
  let start = startIn;
  let run = "";
  let runStart = start;
  let runX = colRef.col;
  const flush = (end: number, x: number, to: number): void => {
    if (run !== "") {
      segs.push({ start: runStart, end, x: lead + x, width: to - x, text: run, face, unit: false, glyph: null });
      run = "";
    }
  };
  if (!text.includes("\t")) {
    const w = strWidth(text);
    run = text;
    flush(start + charLen(text), colRef.col, colRef.col + w);
    colRef.col += w;
    return;
  }
  for (const g of graphemes(text)) {
    const count = charLen(g);
    if (g === "\t") {
      flush(start, runX, colRef.col);
      const w = cells(g, colRef.col);
      segs.push({ start, end: start + 1, x: lead + colRef.col, width: w, text: " ".repeat(w), face, unit: true, glyph: null });
      colRef.col += w;
      start += 1;
      runStart = start;
      runX = colRef.col;
    } else {
      run += g;
      colRef.col += graphemeWidth(g);
      start += count;
    }
  }
  flush(start, runX, colRef.col);
}

export function sameGlyph(a: Glyph | null, b: Glyph | null): boolean {
  return a === null || b === null ? a === b : glyphEq(a, b);
}
