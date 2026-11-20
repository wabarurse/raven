import { charLen } from "../rope";
import { alignedTable, cellRanges, escapePipes, findMarkdownTables, separatorRow, serializeTable, squared, tableWidth, type Align, type MarkdownTable } from "../tables";
import { isJsSpace, strWidth } from "../text";
import { EditorCore, caret, selEmpty, selFrom, selTo, type CellAt, type CellSpan, type TableBlock } from "./core";
import type { EditKind } from "./history";
import { F, spansAndLinks } from "./inline";
import { Layout, TABLE_BODY, TABLE_HEADER, TABLE_SEPARATOR, type CellSpec, type Form, type LinkDecor, type TableMark } from "./layout";
import { HAS_PIPE, IS_SEPARATOR } from "./scan";
import type { Action, Motion } from "./types";

type Arrive = { t: "start" } | { t: "end" } | { t: "col"; col: number; onFirst: boolean };

export type TableMenuItem = [string, boolean];

export type TableMenu = { at: [number, number, number]; items: TableMenuItem[] };

export const TABLE_MENU = [
  "insert row above",
  "insert row below",
  "delete row",
  "move row up",
  "move row down",
  "insert column left",
  "insert column right",
  "delete column",
  "move column left",
  "move column right",
  "align left",
  "align center",
  "align right",
];

function blockRows(b: TableBlock): number {
  return b.last - b.first;
}

function lineOfRow(b: TableBlock, row: number): number {
  return row === 0 ? b.first : b.first + row + 1;
}

function rowOfLine(b: TableBlock, line: number): number {
  return line === b.first ? 0 : line - b.first - 1;
}

function blockEq(a: TableBlock, b: TableBlock): boolean {
  return a.first === b.first && a.last === b.last;
}

export function cellSpans(text: string): CellSpan[] {
  const ranges = cellRanges(text);
  const chars = (unit: number): number => charLen(text.slice(0, unit));
  return ranges.map((range, index) => {
    const gapEnd = ranges[index + 1]?.start ?? text.length;
    const gap = text.slice(Math.min(range.end, gapEnd), gapEnd);
    const pipe = gap.indexOf("|");
    let limit: number;
    if (pipe >= 0) {
      const before = gap.slice(0, pipe);
      const last = before[before.length - 1];
      limit = range.end + pipe - (last !== undefined && isJsSpace(last) ? last.length : 0);
    } else {
      limit = text.length;
    }
    return { start: chars(range.start), end: chars(range.end), limit: chars(limit) };
  });
}

function breakParts(text: string): Array<[number, string]> {
  const parts: Array<[number, string]> = [];
  const cs = Array.from(text);
  let from = 0;
  let at = 0;
  while (at < cs.length) {
    if (cs[at] === "<" && cs.length - at >= 4 && (cs[at + 1] ?? "").toLowerCase() === "b" && (cs[at + 2] ?? "").toLowerCase() === "r") {
      let end = at + 3;
      while (end < cs.length && /^[\t\n\f\r ]$/.test(cs[end] ?? "")) {
        end++;
      }
      if (cs[end] === "/") {
        end++;
      }
      if (cs[end] === ">") {
        parts.push([from, cs.slice(from, at).join("")]);
        at = end + 1;
        from = at;
        continue;
      }
    }
    at++;
  }
  parts.push([from, cs.slice(from).join("")]);
  return parts;
}

function fitColumns(widths: number[], room: number): void {
  const LEAST = 3;
  const total = (): number => 1 + widths.reduce((s, w) => s + w + 3, 0);
  while (total() > room) {
    const widest = Math.max(...widths);
    if (widths.length === 0 || widest <= LEAST) {
      return;
    }
    const below = Math.max(Math.max(LEAST, ...widths.filter((w) => w < widest)), LEAST);
    const count = widths.filter((w) => w === widest).length;
    const over = total() - room;
    const cut = Math.min(widest - below, Math.ceil(over / count));
    for (let i = 0; i < widths.length; i++) {
      if (widths[i] === widest) {
        widths[i] = widest - cut;
      }
    }
  }
}

function focusEq(a: [number, number, number] | null, b: [number, number, number] | null): boolean {
  return a === null || b === null ? a === b : a[0] === b[0] && a[1] === b[1] && a[2] === b[2];
}

function markEq(a: TableMark | null, b: TableMark): boolean {
  if (a === null) {
    return false;
  }
  const fa = a.focus;
  const fb = b.focus;
  const focus = fa === null || fb === null ? fa === fb : fa[0] === fb[0] && fa[1] === fb[1];
  return focus && a.widths.join(",") === b.widths.join(",") && a.role[0] === b.role[0] && a.role[1] === b.role[1];
}

export abstract class EditorTable extends EditorCore {
  abstract step(pos: number, forward: boolean): number;
  abstract wordStep(pos: number, forward: boolean): number;
  abstract deleteRange(from: number, to: number, kind: EditKind, now: number): void;

  tableBlocks(): TableBlock[] {
    if (this.tables !== null && this.tables.revision === this.rev) {
      return this.tables.blocks;
    }
    const blocks: TableBlock[] = [];
    let line = 0;
    const count = this.lines.length;
    while (line + 1 < count) {
      if ((this.record(line).table & HAS_PIPE) !== 0 && (this.record(line + 1).table & IS_SEPARATOR) !== 0) {
        let last = line + 1;
        while (last + 1 < count && (this.record(last + 1).table & HAS_PIPE) !== 0) {
          last++;
        }
        blocks.push({ first: line, last });
        line = last + 1;
      } else {
        line++;
      }
    }
    this.tables = { revision: this.rev, blocks };
    return blocks;
  }

  tableOf(line: number): TableBlock | null {
    if (this.record(line).table === 0) {
      return null;
    }
    const blocks = this.tableBlocks();
    const b = blocks.find((block) => block.last >= line);
    return b !== undefined && b.first <= line ? b : null;
  }

  selectionCell(): CellAt | null {
    const from = selFrom(this.sel);
    const to = selTo(this.sel);
    const line = this.doc.charToLine(from);
    if (this.doc.charToLine(to) !== line) {
      return null;
    }
    const block = this.tableOf(line);
    if (block === null || line === block.first + 1) {
      return null;
    }
    const start = this.lineStart(line);
    const f = from - start;
    const t = to - start;
    const spans = cellSpans(this.lineText(line));
    let index = 0;
    for (let i = spans.length - 1; i >= 0; i--) {
      if ((spans[i]?.start ?? 0) <= f) {
        index = i;
        break;
      }
    }
    const span = spans[index];
    if (span === undefined) {
      return null;
    }
    return f === t || (span.start <= f && t <= span.limit) ? { line, index, span } : null;
  }

  gridOf(line: number): TableBlock | null {
    if (this.editorMode === "source") {
      return null;
    }
    const block = this.tableOf(line);
    if (block === null) {
      return null;
    }
    if (this.editorMode === "live") {
      const [[first, last], cell] = this.revealState();
      if (cell === null && line >= first && line <= last) {
        return null;
      }
    }
    return block;
  }

  editingCell(): [CellAt, TableBlock] | null {
    if (this.editorMode !== "live") {
      return null;
    }
    const cell = this.revealState()[1];
    if (cell === null) {
      return null;
    }
    const block = this.tableOf(cell.line);
    return block === null ? null : [cell, block];
  }

  private cellEdge(cell: CellAt): number {
    const to = selTo(this.sel) - this.lineStart(cell.line);
    return Math.max(cell.span.end, Math.min(to, cell.span.limit));
  }

  private cellLayout(text: string, form: Form, width: number, header: boolean): Layout {
    const [spans, links] = spansAndLinks(text, { t: "paragraph" }, 0, false);
    if (header) {
      for (const s of spans) {
        s.face = { ...s.face, bits: s.face.bits | F.BOLD };
      }
    }
    const decor: LinkDecor[] = this.links !== null && form === "rendered" ? links.map((l) => this.decor(l)) : [];
    return Layout.build(text, { kind: { t: "paragraph" }, spans, prefix: 0, lang: null, links: decor, embedRows: 0, scale: 1 }, form, width);
  }

  private naturalWidths(line: number): number[] {
    const cached = this.cellWidths[line];
    if (cached !== undefined && cached !== null) {
      return cached;
    }
    const text = this.lineText(line);
    const cs = Array.from(text);
    const widths = cellSpans(text).map((span) => {
      const cell = cs.slice(span.start, span.end).join("");
      let w = 0;
      for (const [, part] of breakParts(cell)) {
        w = Math.max(w, this.cellLayout(part, "rendered", 65535, false).rowWidth(0));
      }
      return Math.min(w, 65535);
    });
    this.cellWidths[line] = widths;
    return widths;
  }

  private tableAlign(block: TableBlock): Align[] {
    return separatorRow(this.lineText(block.first + 1)) ?? [];
  }

  private columnWidths(block: TableBlock, focus: [number, number, number] | null): number[] {
    const key = `${String(this.rev)}:${String(this.width)}`;
    if (this.grids.key !== key) {
      this.grids = { key, entries: [] };
    }
    const hit = this.grids.entries.find((e) => e.first === block.first && focusEq(e.focus, focus));
    if (hit !== undefined) {
      return hit.widths;
    }
    const widths = new Array<number>(this.tableAlign(block).length).fill(3);
    for (let line = block.first; line <= block.last; line++) {
      if (line === block.first + 1) {
        continue;
      }
      const natural = this.naturalWidths(line);
      while (widths.length < natural.length) {
        widths.push(3);
      }
      natural.forEach((w, i) => {
        widths[i] = Math.max(widths[i] ?? 3, w);
      });
    }
    if (focus !== null) {
      const [line, index, edge] = focus;
      const text = this.lineText(line);
      const span = cellSpans(text)[index];
      if (span !== undefined && widths[index] !== undefined) {
        const source = Array.from(text).slice(span.start, edge).join("");
        widths[index] = Math.max(widths[index] ?? 3, Math.min(strWidth(source), 65535));
      }
    }
    fitColumns(widths, this.wrapWidth());
    this.grids.entries.push({ first: block.first, focus, widths });
    return widths;
  }

  tableLayout(line: number): Layout | null {
    const block = this.gridOf(line);
    if (block === null) {
      return null;
    }
    const ec = this.editingCell();
    const editing = ec !== null && blockEq(ec[1], block) ? ec[0] : null;
    const tableFocus: [number, number, number] | null = editing === null ? null : [editing.line, editing.index, this.cellEdge(editing)];
    const widths = this.columnWidths(block, tableFocus);
    const d = line - block.first;
    const role = d === 0 ? TABLE_HEADER : d === 1 ? TABLE_SEPARATOR : TABLE_BODY;
    const focus: [number, number] | null = tableFocus !== null && tableFocus[0] === line ? [tableFocus[1], tableFocus[2]] : null;
    const mark: TableMark = { widths, focus, role: [role, line === block.last] };
    const cached = this.layouts[line];
    if (cached !== undefined && cached !== null && markEq(cached.table, mark)) {
      return cached;
    }
    const text = this.lineText(line);
    const cs = Array.from(text);
    const len = cs.length;
    const cells: CellSpec[] = [];
    if (role !== TABLE_SEPARATOR) {
      const align = this.tableAlign(block);
      const spans = cellSpans(text);
      widths.forEach((w, index) => {
        const a = align[index];
        const al = a === "center" ? 1 : a === "right" ? 2 : 0;
        const span = spans[index];
        if (span === undefined) {
          cells.push({ start: len, end: len, parts: [], align: al });
          return;
        }
        if (focus !== null && focus[0] === index) {
          const edge = focus[1];
          const source = cs.slice(span.start, edge).join("");
          cells.push({ start: span.start, end: edge, parts: [[0, this.cellLayout(source, "revealed", w, false)]], align: al });
          return;
        }
        const cell = cs.slice(span.start, span.end).join("");
        const parts: Array<[number, Layout]> = breakParts(cell).map(([at, part]) => [at, this.cellLayout(part, "rendered", w, role === TABLE_HEADER)]);
        cells.push({ start: span.start, end: span.end, parts, align: al });
      });
    }
    const layout = Layout.tableLine("rendered", len, mark, cells);
    this.layouts[line] = layout;
    return layout;
  }

  private blockRange(block: TableBlock): [number, number] {
    return [this.lineStart(block.first), this.lineStart(block.last) + this.lineLen(block.last)];
  }

  private tableModel(block: TableBlock): MarkdownTable | null {
    const [from, to] = this.blockRange(block);
    const text = this.doc.slice(from, to);
    const found = findMarkdownTables(text);
    const only = found[0];
    if (found.length !== 1 || only === undefined || only.from !== 0 || only.to !== text.length) {
      return null;
    }
    const table = squared(only);
    const ec = this.editingCell();
    if (ec !== null && blockEq(ec[1], block)) {
      const cell = ec[0];
      const edge = this.cellEdge(cell);
      const source = Array.from(this.lineText(cell.line)).slice(cell.span.start, edge).join("");
      const row = table.rows[rowOfLine(block, cell.line)];
      if (row !== undefined && cell.index < row.length) {
        row[cell.index] = source;
      }
    }
    return table;
  }

  private tableCommit(block: TableBlock, table: MarkdownTable, now: number): boolean {
    const [from, to] = this.blockRange(block);
    const old = Array.from(this.doc.slice(from, to));
    const next = Array.from(serializeTable(table));
    if (old.join("") === next.join("")) {
      return false;
    }
    let head = 0;
    while (head < old.length && head < next.length && old[head] === next[head]) {
      head++;
    }
    const room = Math.min(old.length, next.length) - head;
    let tail = 0;
    while (tail < room && old[old.length - 1 - tail] === next[next.length - 1 - tail]) {
      tail++;
    }
    const insert = next.slice(head, next.length - tail).join("");
    this.edit([[from + head, old.length - head - tail, insert]], { ...this.sel }, "other", now);
    return true;
  }

  private focusCell(first: number, row: number, column: number, arrive: Arrive): void {
    const block = this.tableOf(first);
    if (block === null) {
      return;
    }
    const line = lineOfRow(block, Math.min(row, blockRows(block) - 1));
    const spans = cellSpans(this.lineText(line));
    if (spans.length === 0) {
      return;
    }
    const index = Math.min(column, spans.length - 1);
    const start = this.lineStart(line);
    const span = spans[index] ?? { start: 0, end: 0, limit: 0 };
    this.sel = caret(start + span.end);
    this.stickEnd = false;
    let at: number;
    if (arrive.t === "end") {
      at = span.end;
    } else if (arrive.t === "start") {
      at = span.start;
    } else {
      const layout = this.layout(line);
      const [firstRow, lastRow] = layout.cellRows(index);
      at = layout.cellHit(arrive.onFirst ? firstRow : lastRow, index, arrive.col);
    }
    this.sel = caret(start + at);
  }

  private tableGo(block: TableBlock, row: number, column: number, arrive: Arrive, now: number): void {
    const table = this.tableModel(block);
    if (table !== null) {
      if (row >= table.rows.length) {
        table.rows.push(new Array<string>(tableWidth(table)).fill(""));
      }
      this.tableCommit(block, table, now);
    }
    this.focusCell(block.first, row, column, arrive);
  }

  private tableLeave(block: TableBlock, forward: boolean, now: number): void {
    const [from, to] = this.blockRange(block);
    if (forward) {
      if (to === this.doc.lenChars()) {
        this.edit([[to, 0, "\n"]], caret(to + 1), "other", now);
      } else {
        this.sel = caret(to + 1);
      }
    } else if (from === 0) {
      this.edit([[0, 0, "\n"]], caret(0), "other", now);
    } else {
      this.sel = caret(from - 1);
    }
    this.stickEnd = false;
  }

  private tableNormalise(cell: CellAt, block: TableBlock, now: number): void {
    const table = this.tableModel(block);
    if (table === null) {
      return;
    }
    const start = this.lineStart(cell.line);
    const relative = (at: number): number => Math.max(0, at - start - cell.span.start);
    const anchor = relative(this.sel.anchor);
    const head = relative(this.sel.head);
    if (!this.tableCommit(block, table, now)) {
      return;
    }
    const start2 = this.lineStart(cell.line);
    const span = cellSpans(this.lineText(cell.line))[cell.index];
    if (span !== undefined) {
      const place = (at: number): number => start2 + Math.min(span.start + at, span.limit);
      this.sel = { anchor: place(anchor), head: place(head) };
    }
  }

  tableAction(action: Action, now: number): boolean {
    if (action.t === "click" && action.count === 1 && !action.extend) {
      return this.tableClick(action.x, action.y, now);
    }
    const ec = this.editingCell();
    if (ec === null) {
      return false;
    }
    const [cell, block] = ec;
    if (this.gridOf(cell.line) === null) {
      return false;
    }
    const start = this.lineStart(cell.line);
    const lo = start + cell.span.start;
    const hi = start + this.cellEdge(cell);
    const row = rowOfLine(block, cell.line);
    const column = cell.index;
    const width = Math.max(cellSpans(this.lineText(block.first)).length, this.tableAlign(block).length);
    const inCell = lo <= selFrom(this.sel) && selTo(this.sel) <= hi;
    switch (action.t) {
      case "move":
        return this.tableMove(action.motion, action.extend, cell, block, lo, hi, now);
      case "indent": {
        this.pendingClosers = [];
        const next = row * width + column + 1;
        this.tableGo(block, Math.floor(next / width), next % width, { t: "end" }, now);
        return true;
      }
      case "outdent": {
        this.pendingClosers = [];
        const idx = row * width + column;
        if (idx > 0) {
          const previous = idx - 1;
          this.tableGo(block, Math.floor(previous / width), previous % width, { t: "end" }, now);
        } else {
          this.tableLeave(block, false, now);
        }
        return true;
      }
      case "newline":
        this.pendingClosers = [];
        this.tableGo(block, row + 1, column, { t: "end" }, now);
        return true;
      case "exitCodeBlock":
        this.pendingClosers = [];
        this.tableLeave(block, true, now);
        return true;
      case "selectAll":
        this.sel = { anchor: lo, head: hi };
        return true;
      case "toggleTask":
        return true;
      case "format": {
        const f = action.format;
        if (!["bold", "italic", "strike", "highlight", "code", "link", "wiki", "comment"].includes(f)) {
          return true;
        }
        this.tableNormalise(cell, block, now);
        return false;
      }
      default:
        break;
    }
    if ((action.t === "insert" || action.t === "paste" || action.t === "softBreak") && !inCell) {
      return true;
    }
    if (action.t === "insert") {
      this.tableNormalise(cell, block, now);
      if (action.c !== "|") {
        return false;
      }
      const prev = selFrom(this.sel) > 0 ? this.charAt(selFrom(this.sel) - 1) : null;
      this.pendingClosers = [];
      this.replaceSelection(prev === "\\" ? "|" : "\\|", "type", now);
      return true;
    }
    if (action.t === "paste") {
      this.tableNormalise(cell, block, now);
      this.pendingClosers = [];
      const text = escapePipes(action.text.replaceAll("\r\n", "\n").replace(/[\n\r]/g, "<br>"));
      if (text !== "") {
        this.replaceSelection(text, "other", now);
      }
      return true;
    }
    if (action.t === "softBreak") {
      this.tableNormalise(cell, block, now);
      this.pendingClosers = [];
      this.replaceSelection("<br>", "other", now);
      return true;
    }
    if ((action.t === "backspace" || action.t === "backspaceWord") && selEmpty(this.sel) && this.sel.head <= lo) {
      return true;
    }
    if ((action.t === "delete" || action.t === "deleteWord") && selEmpty(this.sel) && this.sel.head >= hi) {
      return true;
    }
    if (action.t === "backspace" || action.t === "backspaceWord" || action.t === "delete" || action.t === "deleteWord" || action.t === "cut") {
      if (selEmpty(this.sel) && action.t === "cut") {
        return true;
      }
      this.tableNormalise(cell, block, now);
      if (!selEmpty(this.sel)) {
        return false;
      }
      const ec2 = this.editingCell();
      if (ec2 === null) {
        return true;
      }
      const c2 = ec2[0];
      const s2 = this.lineStart(c2.line);
      const lo2 = s2 + c2.span.start;
      const hi2 = s2 + this.cellEdge(c2);
      const head = this.sel.head;
      if (action.t === "backspace") {
        return false;
      }
      let from: number;
      let to: number;
      let kind: EditKind;
      if (action.t === "delete") {
        from = head;
        to = Math.min(this.step(head, true), hi2);
        kind = "deleteForward";
      } else if (action.t === "backspaceWord") {
        from = Math.max(this.wordStep(head, false), lo2);
        to = head;
        kind = "other";
      } else {
        from = head;
        to = Math.min(this.wordStep(head, true), hi2);
        kind = "other";
      }
      this.pendingClosers = [];
      this.deleteRange(from, to, kind, now);
      return true;
    }
    return false;
  }

  private tableMove(motion: Motion, extend: boolean, cell: CellAt, block: TableBlock, lo: number, hi: number, now: number): boolean {
    const sel = { ...this.sel };
    const row = rowOfLine(block, cell.line);
    const column = cell.index;
    const width = Math.max(cellSpans(this.lineText(block.first)).length, this.tableAlign(block).length);
    const lastRow = cell.line === block.last;
    const vertical = motion === "up" || motion === "down";
    const start = this.lineStart(cell.line);
    const clamp = (v: number): number => Math.min(Math.max(v, lo), hi);
    let within: number | null;
    switch (motion) {
      case "pageUp":
      case "pageDown":
        return false;
      case "left":
        within = !extend && !selEmpty(sel) ? selFrom(sel) : sel.head > lo ? Math.max(this.step(sel.head, false), lo) : null;
        break;
      case "right":
        within = !extend && !selEmpty(sel) ? selTo(sel) : sel.head < hi ? Math.min(this.step(sel.head, true), hi) : null;
        break;
      case "wordLeft":
        within = clamp(this.wordStep(sel.head, false));
        break;
      case "wordRight":
        within = clamp(this.wordStep(sel.head, true));
        break;
      case "lineStart":
      case "docStart":
        within = lo;
        break;
      case "lineEnd":
      case "docEnd":
        within = hi;
        break;
      default: {
        const layout = this.layout(cell.line);
        const at = clamp(sel.head) - start;
        const on = layout.rowOf(at, false);
        if (this.goalCol === null) {
          this.goalCol = layout.colOf(on, at);
        }
        const goal = this.goalCol;
        const [first, last] = layout.cellRows(column);
        if (motion === "up" && on > first) {
          within = start + layout.cellHit(on - 1, column, goal);
        } else if (motion === "down" && on < last) {
          within = start + layout.cellHit(on + 1, column, goal);
        } else {
          within = null;
        }
      }
    }
    const goal = this.goalCol;
    if (within !== null) {
      const head = clamp(within);
      this.sel = extend ? { anchor: sel.anchor, head } : caret(head);
    } else if (extend) {
      const head = motion === "up" || motion === "left" ? lo : hi;
      this.sel = { anchor: sel.anchor, head };
    } else if (motion === "up" && row > 0) {
      this.tableGo(block, row - 1, column, { t: "col", col: goal ?? 0, onFirst: false }, now);
    } else if (motion === "down" && !lastRow) {
      this.tableGo(block, row + 1, column, { t: "col", col: goal ?? 0, onFirst: true }, now);
    } else if (motion === "left" && column > 0) {
      this.tableGo(block, row, column - 1, { t: "end" }, now);
    } else if (motion === "left" && row > 0) {
      this.tableGo(block, row - 1, Math.max(0, width - 1), { t: "end" }, now);
    } else if (motion === "right" && column + 1 < width) {
      this.tableGo(block, row, column + 1, { t: "start" }, now);
    } else if (motion === "right" && !lastRow) {
      this.tableGo(block, row + 1, 0, { t: "start" }, now);
    } else if (motion === "up" || motion === "left") {
      this.tableLeave(block, false, now);
    } else {
      this.tableLeave(block, true, now);
    }
    this.stickEnd = false;
    this.afterMotion(vertical);
    if (vertical) {
      this.goalCol = goal;
    }
    return true;
  }

  snapIntoCell(forward: boolean): void {
    if (this.editorMode !== "live" || !selEmpty(this.sel)) {
      return;
    }
    const line = this.doc.charToLine(this.sel.head);
    const block = this.tableOf(line);
    if (block === null) {
      return;
    }
    const start = this.lineStart(line);
    if (line === block.first + 1) {
      if (forward && block.last > line) {
        this.focusCell(block.first, 1, 0, { t: "start" });
      } else {
        this.focusCell(block.first, 0, Number.MAX_SAFE_INTEGER, { t: "end" });
      }
      return;
    }
    const at = this.sel.head - start;
    const spans = cellSpans(this.lineText(line));
    if (spans.length === 0 || spans.some((s) => s.start <= at && at <= s.limit)) {
      return;
    }
    let target: number;
    if (forward) {
      const s = spans.find((sp) => sp.start >= at);
      target = s === undefined ? (spans[spans.length - 1]?.end ?? 0) : s.start;
    } else {
      const s = [...spans].reverse().find((sp) => sp.limit <= at);
      target = s === undefined ? (spans[0]?.start ?? 0) : s.end;
    }
    this.sel = caret(start + target);
    this.stickEnd = false;
  }

  keepInCell(anchor: number): void {
    if (this.editorMode !== "live") {
      return;
    }
    const line = this.doc.charToLine(Math.min(anchor, this.doc.lenChars()));
    const block = this.tableOf(line);
    if (block === null || line === block.first + 1) {
      return;
    }
    const start = this.lineStart(line);
    const at = anchor - start;
    const spans = cellSpans(this.lineText(line));
    const span = [...spans].reverse().find((s) => s.start <= at) ?? spans[0];
    if (span === undefined) {
      return;
    }
    const lo = start + span.start;
    let hi = start + Math.max(span.limit, span.end);
    hi = selTo(this.sel) <= hi ? hi : start + span.end;
    const clamp = (v: number): number => Math.min(Math.max(v, lo), hi);
    this.sel = { anchor: clamp(this.sel.anchor), head: clamp(this.sel.head) };
  }

  private tableClick(x: number, y: number, now: number): boolean {
    if (this.editorMode !== "live") {
      return false;
    }
    const hit = this.hitAtCell(x, y);
    const last = this.lines.length - 1;
    if (hit.below) {
      const block = this.gridOf(last);
      if (block === null) {
        return false;
      }
      this.tableLeave(block, true, now);
      this.afterMotion(false);
      return true;
    }
    const at = hit.at;
    const block = this.gridOf(at.line);
    if (block === null) {
      return false;
    }
    const layout = this.layout(at.line);
    if (!layout.row(at.row).virt) {
      return false;
    }
    if (at.line === last && layout.isBottomBorder(at.row)) {
      this.tableLeave(block, true, now);
      this.afterMotion(false);
      return true;
    }
    const after = this.rowAfter(at);
    const below = after !== null && at.row === 0 && this.gridOf(after.line) !== null ? after : null;
    let target;
    if (below !== null && !this.layout(below.line).row(below.row).virt) {
      target = below;
    } else {
      const before = this.rowBefore(at);
      target = before !== null && this.gridOf(before.line) !== null ? before : null;
    }
    if (target === null || this.layout(target.line).row(target.row).virt) {
      return false;
    }
    const [offset] = this.offsetInRow(target, x);
    this.sel = caret(offset);
    this.stickEnd = false;
    this.afterMotion(false);
    return true;
  }

  tableCell(): [number, number] | null {
    const ec = this.editingCell();
    return ec === null ? null : [rowOfLine(ec[1], ec[0].line), ec[0].index];
  }

  tableMenuAt(x: number, y: number): TableMenu | null {
    if (this.editorMode !== "live") {
      return null;
    }
    const hit = this.hitAtCell(x, y);
    if (hit.below) {
      return null;
    }
    const line = hit.at.line;
    const block = this.gridOf(line);
    if (block === null || line === block.first + 1 || this.layout(line).row(hit.at.row).virt) {
      return null;
    }
    const start = this.lineStart(line);
    const at = hit.offset - start;
    const spans = cellSpans(this.lineText(line));
    let column = 0;
    for (let i = spans.length - 1; i >= 0; i--) {
      if ((spans[i]?.start ?? 0) <= at) {
        column = i;
        break;
      }
    }
    const row = rowOfLine(block, line);
    const ec = this.editingCell();
    if (ec === null || ec[0].line !== line || ec[0].index !== column) {
      this.focusCell(block.first, row, column, { t: "end" });
      this.afterMotion(false);
    }
    const table = this.tableModel(block);
    if (table === null) {
      return null;
    }
    const rows = table.rows.length;
    const width = tableWidth(table);
    const align = table.align[column] ?? "left";
    const enabled = [
      row > 0,
      true,
      row > 0,
      row > 1,
      row > 0 && row + 1 < rows,
      true,
      true,
      width > 1,
      column > 0,
      column + 1 < width,
      align !== "left",
      align !== "center",
      align !== "right",
    ];
    return { at: [block.first, row, column], items: TABLE_MENU.map((name, i): TableMenuItem => [name, enabled[i] ?? false]) };
  }

  tableMenuRun(menu: TableMenu, item: number, now: number): boolean {
    const [first, row, column] = menu.at;
    const entry = menu.items[item];
    if (this.editorMode !== "live" || entry === undefined || !entry[1]) {
      return false;
    }
    const block = this.tableOf(first);
    if (block === null || block.first !== first) {
      return false;
    }
    const table = this.tableModel(block);
    if (table === null) {
      return false;
    }
    const width = tableWidth(table);
    if (row >= table.rows.length || column >= width) {
      return false;
    }
    const blank = (): string[] => new Array<string>(width).fill("");
    const focus: [number, number] = [row, column];
    const swap = <T>(xs: T[], a: number, b: number): void => {
      const t = xs[a];
      const u = xs[b];
      if (t !== undefined && u !== undefined) {
        xs[a] = u;
        xs[b] = t;
      }
    };
    switch (item) {
      case 0:
        table.rows.splice(row, 0, blank());
        break;
      case 1:
        table.rows.splice(row + 1, 0, blank());
        focus[0] = row + 1;
        break;
      case 2:
        table.rows.splice(row, 1);
        focus[0] = Math.min(row, table.rows.length - 1);
        break;
      case 3:
      case 4: {
        const other = item === 3 ? row - 1 : row + 1;
        swap(table.rows, row, other);
        focus[0] = other;
        break;
      }
      case 5:
      case 6: {
        const at = item === 5 ? column : column + 1;
        for (const cells of table.rows) {
          cells.splice(at, 0, "");
        }
        table.align.splice(at, 0, "left");
        focus[1] = at;
        break;
      }
      case 7:
        for (const cells of table.rows) {
          cells.splice(column, 1);
        }
        table.align.splice(column, 1);
        focus[1] = Math.min(column, width - 2);
        break;
      case 8:
      case 9: {
        const other = item === 8 ? column - 1 : column + 1;
        for (const cells of table.rows) {
          swap(cells, column, other);
        }
        swap(table.align, column, other);
        focus[1] = other;
        break;
      }
      case 10:
        table.align[column] = "left";
        break;
      case 11:
        table.align[column] = "center";
        break;
      case 12:
        table.align[column] = "right";
        break;
      default:
        return false;
    }
    const revision = this.rev;
    this.sel = caret(this.lineStart(first));
    this.tableCommit(block, table, now);
    this.focusCell(first, focus[0], focus[1], { t: "end" });
    this.afterMotion(false);
    this.ensureCaretVisible();
    this.refreshFind();
    return this.rev !== revision;
  }

  inTable(line: number): boolean {
    return line < this.lines.length && this.tableOf(line) !== null;
  }

  alignedTableAt(line: number): [number, number, string] | null {
    if (line >= this.lines.length) {
      return null;
    }
    const block = this.tableOf(line);
    if (block === null) {
      return null;
    }
    const from = this.lineStart(block.first);
    const to = this.lineStart(block.last) + this.lineLen(block.last);
    const source = this.doc.slice(from, to);
    const table = findMarkdownTables(source)[0];
    if (table === undefined) {
      return null;
    }
    const aligned = alignedTable(table);
    const end = from + charLen(source.slice(0, table.to));
    const start = from + charLen(source.slice(0, table.from));
    return aligned !== source.slice(table.from, table.to) ? [start, end, aligned] : null;
  }

  tableEnd(line: number): [number, number] | null {
    if (line >= this.lines.length) {
      return null;
    }
    const block = this.tableOf(line);
    if (block === null) {
      return null;
    }
    const columns = Math.max(1, cellRanges(this.lineText(block.first)).length);
    return [this.lineStart(block.last) + this.lineLen(block.last), columns];
  }

  tableCellStep(at: number, forward: boolean): number | null {
    const line = this.doc.charToLine(Math.min(at, this.doc.lenChars()));
    const block = this.tableOf(line);
    if (block === null) {
      return null;
    }
    const cells = (l: number): number[] => {
      if (l === block.first + 1) {
        return [];
      }
      const text = this.lineText(l);
      return cellRanges(text).map((r) => charLen(text.slice(0, r.start)));
    };
    const current = cells(line);
    const col = at - this.lineStart(line);
    let index = -1;
    for (let i = current.length - 1; i >= 0; i--) {
      if ((current[i] ?? 0) <= col) {
        index = i;
        break;
      }
    }
    if (forward) {
      const next = index < 0 ? 0 : index + 1;
      const s = current[next];
      if (s !== undefined) {
        return this.lineStart(line) + s;
      }
      for (let below = line + 1; below <= block.last; below++) {
        const f = cells(below)[0];
        if (f !== undefined) {
          return this.lineStart(below) + f;
        }
      }
      return null;
    }
    if (index > 0) {
      const s = current[index - 1];
      if (s !== undefined) {
        return this.lineStart(line) + s;
      }
    }
    for (let above = line - 1; above >= block.first; above--) {
      const c = cells(above);
      const l = c[c.length - 1];
      if (l !== undefined) {
        return this.lineStart(above) + l;
      }
    }
    return null;
  }
}
