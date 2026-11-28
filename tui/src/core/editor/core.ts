import { Rope, charLen } from "../rope";
import type { Buffer, Transaction, Undone } from "../vim/buffer";
import { codeSpans, glyphEq, listPrefixLen, quotePrefixLen, spansAndLinks, type Link } from "./inline";
import { History, normalizeNewlines, type Change, type EditKind, type Grouping, UndoHistory, type Selection } from "./history";
import * as highlight from "./highlight";
import { Layout, type Form, type LinkDecor, type Seg } from "./layout";
import { emptyCarry, emptyRecord, kindEq, scanLine, type Carry, type LineKind, type LineRecord } from "./scan";
import type { LinkContext } from "./links";

export type Mode = "live" | "source" | "reading";

export const INDENT_UNIT = "    ";

export function caret(at: number): Selection {
  return { anchor: at, head: at };
}

export function selFrom(s: Selection): number {
  return Math.min(s.anchor, s.head);
}

export function selTo(s: Selection): number {
  return Math.max(s.anchor, s.head);
}

export function selEmpty(s: Selection): boolean {
  return s.anchor === s.head;
}

export function selEq(a: Selection, b: Selection): boolean {
  return a.anchor === b.anchor && a.head === b.head;
}

export type RowPos = { line: number; row: number };

export function rowCmp(a: RowPos, b: RowPos): number {
  return a.line !== b.line ? a.line - b.line : a.row - b.row;
}

export function rowEq(a: RowPos, b: RowPos): boolean {
  return a.line === b.line && a.row === b.row;
}

function rowMin(a: RowPos, b: RowPos): RowPos {
  return rowCmp(a, b) <= 0 ? a : b;
}

export type CellSpan = { start: number; end: number; limit: number };

export type CellAt = { line: number; index: number; span: CellSpan };

export type TableBlock = { first: number; last: number };

export type CodeLine = { state: highlight.CodeState | null; tokens: highlight.Tokens };

export type ViewRow = {
  line: number;
  row: number;
  kind: LineKind;
  layout: Layout;
  selected: [number, number] | null;
  matches: Array<[number, number]>;
  fold: boolean | null;
  folded: boolean;
};

export function viewRowText(r: ViewRow): string {
  return r.layout.rowText(r.row);
}

export function viewRowSegs(r: ViewRow): Seg[] {
  return r.layout.rowSegs(r.row);
}

export function viewRowLead(r: ViewRow): number {
  return r.layout.row(r.row).lead;
}

export function viewRowVirtual(r: ViewRow): boolean {
  return r.layout.row(r.row).virt;
}

export function viewRowEmbed(r: ViewRow): number | null {
  return r.layout.embedRow(r.row);
}

export type View = { rows: ViewRow[]; cursor: [number, number] | null };

export type Hit = {
  offset: number;
  sticks: boolean;
  checkbox: [boolean, number, number] | null;
  link: Link | null;
  at: RowPos;
  below: boolean;
  embed: { note: string | null } | null;
};

export type EmbedRows = (text: string, width: number) => number;

type Reveal = { sel: Selection; revision: number; range: [number, number]; cell: CellAt | null };

type Find = { query: string; needle: string[]; matches: Array<[number, number]>; revision: number };

function foldChar(c: string): string {
  const lower = c.toLowerCase();
  return Array.from(lower)[0] ?? c;
}

function mapPos(pos: number, at: number, remove: number, insert: number, assoc: number): number {
  const end = at + remove;
  if (pos < at) {
    return pos;
  }
  if (pos > end) {
    return pos - remove + insert;
  }
  const side = remove === 0 ? assoc : pos === at ? -1 : pos === end ? 1 : assoc;
  return side < 0 ? at : at + insert;
}

export { mapPos };

function undone(changes: Change[], cursor: number): Undone {
  return { changes: changes.map((c) => ({ at: c.at, removed: c.removed, inserted: c.inserted })), cursor };
}

export abstract class EditorCore implements Buffer {
  doc: Rope;
  sel: Selection = caret(0);
  stickEnd = false;
  goalCol: number | null = null;
  editorMode: Mode = "live";
  lines: LineRecord[];
  layouts: Array<Layout | null>;
  code: Array<CodeLine | null>;
  reveal: Reveal | null = null;
  tables: { revision: number; blocks: TableBlock[] } | null = null;
  cellWidths: Array<number[] | null>;
  grids: { key: string; entries: Array<{ first: number; focus: [number, number, number] | null; widths: number[] }> } = { key: "", entries: [] };
  find: Find | null = null;
  links: LinkContext | null = null;
  words = 0;
  history = new History();
  pendingClosers: string[] = [];
  top: RowPos = { line: 0, row: 0 };
  width = 80;
  height = 24;
  scrolloffRows = 0;
  scrolloffHeld = false;
  pastEnd = false;
  rev = 0;
  lastRescanCount = 0;
  embedRowsFn: EmbedRows | null = null;
  embedTrail: string[] = [];
  folds: Array<[number, number]> = [];
  cellEditing = true;
  cursorAt: number | null = null;
  headingScales: number[] = [1, 1, 1, 1, 1, 1];

  constructor(text: string) {
    this.doc = new Rope(normalizeNewlines(text));
    const count = this.doc.lenLines();
    this.lines = Array.from({ length: count }, emptyRecord);
    this.layouts = new Array<Layout | null>(count).fill(null);
    this.code = new Array<CodeLine | null>(count).fill(null);
    this.cellWidths = new Array<number[] | null>(count).fill(null);
    this.rescan(0, count);
  }

  abstract tableLayout(line: number): Layout | null;
  abstract tableOf(line: number): TableBlock | null;
  abstract selectionCell(): CellAt | null;
  abstract embedBlock(layout: Layout, target: string): Layout;
  abstract embedTarget(text: string): string | null;
  abstract renderedLink(line: number, offset: number): Link | null;
  abstract decor(link: Link): LinkDecor;

  text(): string {
    return this.doc.toString();
  }

  hasHistory(): boolean {
    return !this.history.isEmpty();
  }

  takeHistory(): UndoHistory {
    const explicit = this.history.isExplicit();
    const taken = new UndoHistory(this.history, this.text());
    this.history = new History();
    this.history.setExplicit(explicit);
    return taken;
  }

  historyFile(): Uint8Array | null {
    return new UndoHistory(this.history.snapshot(), this.text()).toFile();
  }

  historyDepth(): [number, number] {
    return this.history.depth();
  }

  setExplicitUndo(on: boolean): void {
    this.history.setExplicit(on);
  }

  beginGroup(g: Grouping): void {
    this.history.beginGroup(g);
  }

  endGroup(): void {
    this.history.endGroup();
  }

  setCursorAt(at: number | null): void {
    this.cursorAt = at;
  }

  stuckAtWrap(): boolean {
    return this.stickEnd;
  }

  dropWrapStick(): void {
    this.stickEnd = false;
  }

  setCellEditing(on: boolean): void {
    this.cellEditing = on;
    this.reveal = null;
    this.layouts.fill(null);
  }

  adoptHistory(taken: UndoHistory): boolean {
    if (taken.text !== this.doc.toString()) {
      return false;
    }
    taken.history.seal();
    const explicit = this.history.isExplicit();
    this.history = taken.history;
    this.history.setExplicit(explicit);
    return true;
  }

  rope(): Rope {
    return this.doc;
  }

  revision(): number {
    return this.rev;
  }

  selection(): Selection {
    return { ...this.sel };
  }

  lenChars(): number {
    return this.doc.lenChars();
  }

  lineCount(): number {
    return this.doc.lenLines();
  }

  wordCount(): number {
    return this.words;
  }

  utf16Len(): number {
    return this.doc.lenUnits();
  }

  lineKind(line: number): LineKind {
    return (this.lines[line] ?? emptyRecord()).kind;
  }

  record(line: number): LineRecord {
    return this.lines[line] ?? emptyRecord();
  }

  listDepth(line: number): number {
    return this.record(line).depth;
  }

  mode(): Mode {
    return this.editorMode;
  }

  setMode(mode: Mode): void {
    if (mode === this.editorMode) {
      return;
    }
    this.editorMode = mode;
    this.history.seal();
    this.pendingClosers = [];
    if (mode === "reading") {
      this.clampTop();
    } else {
      this.ensureCaretVisible();
    }
  }

  lastRescan(): number {
    return this.lastRescanCount;
  }

  selectedText(): string | null {
    return selEmpty(this.sel) ? null : this.doc.slice(selFrom(this.sel), selTo(this.sel));
  }

  setSelection(sel: Selection): void {
    const len = this.doc.lenChars();
    this.sel = { anchor: Math.min(sel.anchor, len), head: Math.min(sel.head, len) };
    this.afterMotion(false);
    this.ensureCaretVisible();
  }

  setHeadingScales(scales: number[]): void {
    const next = scales.map((s) => Math.min(Math.max(s, 1), 7));
    if (next.join(",") !== this.headingScales.join(",")) {
      this.headingScales = next;
      this.layouts.fill(null);
      this.clampTop();
    }
  }

  getHeadingScales(): number[] {
    return [...this.headingScales];
  }

  setEmbedRows(rows: EmbedRows | null): void {
    this.embedRowsFn = rows;
    this.embedsChanged();
  }

  embedsChanged(): void {
    this.layouts.fill(null);
    this.clampTop();
  }

  setViewport(widthIn: number, heightIn: number): void {
    const width = Math.max(2, widthIn);
    const height = Math.max(1, heightIn);
    if (width !== this.width) {
      this.layouts.fill(null);
      this.top = { line: this.top.line, row: 0 };
    }
    const grew = width !== this.width || height !== this.height;
    this.width = width;
    this.height = height;
    if (grew) {
      this.ensureCaretVisible();
    }
  }

  setScrolloff(rows: number): void {
    this.scrolloffRows = rows;
    this.ensureCaretVisible();
  }

  scrolloff(): number {
    return this.scrolloffRows;
  }

  setScrollPastEnd(on: boolean): void {
    this.pastEnd = on;
    this.clampTop();
  }

  lineText(line: number): string {
    const start = this.doc.lineToChar(line);
    return this.doc.slice(start, start + this.doc.lineLen(line));
  }

  lineStart(line: number): number {
    return this.doc.lineToChar(line);
  }

  lineLen(line: number): number {
    return this.doc.lineLen(line);
  }

  charAt(at: number): string | null {
    return at < this.doc.lenChars() ? this.doc.char(at) : null;
  }

  wrapWidth(): number {
    return Math.max(1, this.width - 1);
  }

  revealRange(): [number, number] {
    return this.revealState()[0];
  }

  revealState(): [[number, number], CellAt | null] {
    const r = this.reveal;
    if (r !== null && selEq(r.sel, this.sel) && r.revision === this.rev) {
      return [r.range, r.cell];
    }
    let first = this.doc.charToLine(selFrom(this.sel));
    let last = this.doc.charToLine(selTo(this.sel));
    while (first > 0 && (this.record(first).kind.t === "fenceBody" || this.record(first).kind.t === "fenceClose")) {
      first -= 1;
    }
    while (last + 1 < this.lines.length && (this.record(last).kind.t === "fenceOpen" || this.record(last).kind.t === "fenceBody")) {
      last += 1;
    }
    const cell = this.cellEditing ? this.selectionCell() : null;
    if (cell === null) {
      const a = this.tableOf(first);
      if (a !== null) {
        first = a.first;
      }
      const b = this.tableOf(last);
      if (b !== null) {
        last = b.last;
      }
    }
    this.reveal = { sel: { ...this.sel }, revision: this.rev, range: [first, last], cell };
    return [[first, last], cell];
  }

  formOf(line: number): Form {
    if (this.editorMode === "source") {
      return "source";
    }
    if (this.editorMode === "reading") {
      return "rendered";
    }
    const [first, last] = this.revealRange();
    return line >= first && line <= last ? "revealed" : "rendered";
  }

  layout(line: number): Layout {
    if (this.record(line).table !== 0) {
      const t = this.tableLayout(line);
      if (t !== null) {
        return t;
      }
    }
    const form = this.formOf(line);
    const cached = this.layouts[line];
    if (cached !== undefined && cached !== null && cached.form === form && cached.table === null) {
      return cached;
    }
    const text = this.lineText(line);
    const record = this.record(line);
    let spans;
    let links: Link[];
    if (record.kind.t === "fenceBody") {
      const code = this.codeTokens(line);
      spans = codeSpans(charLen(text), code.tokens);
      links = [];
    } else {
      const inComment = line > 0 && this.record(line - 1).carry.comment;
      [spans, links] = spansAndLinks(text, record.kind, record.depth, inComment);
    }
    const decor: LinkDecor[] = this.links !== null && (form === "revealed" || form === "rendered") ? links.map((l) => this.decor(l)) : [];
    const k = record.kind.t;
    const prefix = k === "listItem" || k === "task" ? listPrefixLen(text) : k === "quote" ? quotePrefixLen(text) : 0;
    const lang = k === "fenceOpen" ? highlight.language(text) : null;
    const isCode = k === "fenceOpen" || k === "fenceBody" || k === "fenceClose";
    const noteEmbed = !isCode && form !== "source" ? this.embedTarget(text) : null;
    let embedRows = 0;
    if (this.embedRowsFn !== null && !isCode && noteEmbed === null && text.includes("![")) {
      embedRows = this.embedRowsFn(text, this.wrapWidth());
    }
    const scale = record.kind.t === "heading" && form !== "source" ? (this.headingScales[Math.min(Math.max(record.kind.level, 1), 6) - 1] ?? 1) : 1;
    let layout = Layout.build(text, { kind: record.kind, spans, prefix, lang, links: decor, embedRows, scale }, form, this.wrapWidth());
    if (noteEmbed !== null) {
      layout = this.embedBlock(layout, noteEmbed);
    }
    this.layouts[line] = layout;
    return layout;
  }

  private codeTokens(line: number): CodeLine {
    const cached = this.code[line];
    if (cached !== undefined && cached !== null) {
      return cached;
    }
    let from = line;
    while (from > 0 && this.record(from - 1).kind.t === "fenceBody" && (this.code[from - 1] ?? null) === null) {
      from -= 1;
    }
    let state: highlight.CodeState | null = null;
    if (from > 0) {
      const above = from - 1;
      const kind = this.record(above).kind.t;
      if (kind === "fenceBody") {
        const c = this.code[above] ?? null;
        state = c === null || c.state === null ? null : { ...c.state };
      } else if (kind === "fenceOpen") {
        const lang = highlight.language(this.lineText(above));
        state = lang === null ? null : highlight.start(lang);
      }
    }
    for (let at = from; at <= line; at++) {
      const tokens = state === null ? [] : highlight.line(state, this.lineText(at));
      this.code[at] = { state: state === null ? null : { ...state }, tokens };
    }
    return this.code[line] ?? { state: null, tokens: [] };
  }

  splice(at: number, remove: number, insert: string): string {
    const first = this.doc.charToLine(at);
    const last = this.doc.charToLine(at + remove);
    const codeBefore = this.code[last] ?? null;
    const removed = this.doc.slice(at, at + remove);
    this.mapFolds(at, remove, charLen(insert));
    this.doc.splice(at, remove, insert);
    let fresh = 1;
    for (let i = 0; i < insert.length; i++) {
      if (insert.charCodeAt(i) === 10) {
        fresh++;
      }
    }
    for (let l = first; l <= last; l++) {
      this.words -= this.record(l).words;
    }
    const count = last - first + 1;
    this.lines.splice(first, count, ...Array.from({ length: fresh }, emptyRecord));
    this.layouts.splice(first, count, ...new Array<Layout | null>(fresh).fill(null));
    this.cellWidths.splice(first, count, ...new Array<number[] | null>(fresh).fill(null));
    this.code.splice(first, count, ...new Array<CodeLine | null>(fresh).fill(null));
    const stop = this.rescan(first, fresh);
    this.settleCode(first + fresh - 1, stop, codeBefore);
    this.rev += 1;
    return removed;
  }

  private settleCode(lastFresh: number, stop: number, before: CodeLine | null): void {
    const next = lastFresh + 1;
    let at = Math.max(next, stop);
    if (at >= this.code.length || (this.code[at] ?? null) === null) {
      return;
    }
    if (stop <= next && this.record(lastFresh).kind.t === "fenceBody" && before !== null) {
      const now = this.codeTokens(lastFresh).state;
      if (JSON.stringify(now) === JSON.stringify(before.state)) {
        return;
      }
    }
    while (at < this.code.length && (this.code[at] ?? null) !== null) {
      this.code[at] = null;
      this.layouts[at] = null;
      at += 1;
    }
  }

  private rescan(first: number, fresh: number): number {
    let carry: Carry = first === 0 ? emptyCarry() : this.record(first - 1).carry;
    let scanned = 0;
    let stop = this.lines.length;
    for (let line = first; line < this.lines.length; line++) {
      const record = scanLine(this.lineText(line), carry);
      scanned += 1;
      if (line >= first + fresh) {
        if (recordEq(record, this.record(line))) {
          stop = line;
          break;
        }
        this.layouts[line] = null;
        this.cellWidths[line] = null;
        this.code[line] = null;
      }
      this.words = this.words - this.record(line).words + record.words;
      this.lines[line] = record;
      carry = record.carry;
    }
    this.lastRescanCount = scanned;
    return stop;
  }

  edit(changes: Array<[number, number, string]>, after: Selection, kind: EditKind, now: number): void {
    const before = { ...this.sel };
    const log: Change[] = [];
    for (const [at, remove, inserted] of changes) {
      const removed = this.splice(at, remove, inserted);
      log.push({ at, removed, inserted });
    }
    this.history.record(log, before, after, kind, now);
    this.sel = { ...after };
    this.stickEnd = false;
    this.goalCol = null;
    this.settleFolds();
  }

  replaceSelection(text: string, kind: EditKind, now: number): void {
    const from = selFrom(this.sel);
    const to = selTo(this.sel);
    this.edit([[from, to - from, text]], caret(from + charLen(text)), kind, now);
  }

  editorUndo(): Undone | null {
    const step = this.history.takeUndo();
    if (step === null) {
      return null;
    }
    for (let i = step.changes.length - 1; i >= 0; i--) {
      const c = step.changes[i];
      if (c !== undefined) {
        this.splice(c.at, charLen(c.inserted), c.removed);
      }
    }
    this.sel = { ...step.before };
    this.settleFolds();
    return undone(step.changes, step.before.head);
  }

  editorRedo(): Undone | null {
    const step = this.history.takeRedo();
    if (step === null) {
      return null;
    }
    for (const c of step.changes) {
      this.splice(c.at, charLen(c.removed), c.inserted);
    }
    this.sel = { ...step.after };
    this.settleFolds();
    return undone(step.changes, step.before.head);
  }

  afterMotion(vertical: boolean): void {
    this.settleFolds();
    this.history.seal();
    this.pendingClosers = [];
    if (!vertical) {
      this.goalCol = null;
    }
  }

  apply(tx: Transaction): void {
    const len = this.doc.lenChars();
    if (tx.group === "new") {
      this.sel = caret(Math.min(tx.cursor, len));
    }
    const changes: Array<[number, number, string]> = [];
    let end = 0;
    let ropeLen = len;
    for (const e of tx.edits) {
      const at = Math.min(e.at, ropeLen);
      const remove = Math.min(e.remove, ropeLen - at);
      const n = charLen(e.insert);
      ropeLen = ropeLen - remove + n;
      end = at + n;
      changes.push([at, remove, e.insert]);
    }
    const explicit = this.history.isExplicit();
    this.history.setExplicit(true);
    this.history.beginGroup(tx.group === "new" ? "new" : "join");
    this.pendingClosers = [];
    this.edit(changes, caret(Math.min(end, ropeLen)), "other", 0);
    this.history.endGroup();
    this.history.setExplicit(explicit);
    this.refreshFind();
  }

  undo(): Undone | null {
    this.pendingClosers = [];
    const u = this.editorUndo();
    this.refreshFind();
    return u;
  }

  redo(): Undone | null {
    this.pendingClosers = [];
    const r = this.editorRedo();
    this.refreshFind();
    return r;
  }

  getFolds(): Array<[number, number]> {
    return this.folds.map(([a, b]): [number, number] => [a, b]);
  }

  private lineEnd(line: number): number {
    return this.lineStart(line) + this.lineLen(line);
  }

  foldable(line: number): [number, number] | null {
    const kind = this.record(line).kind;
    const last = kind.t === "heading" ? this.sectionEnd(line, kind.level) : this.blockEnd(line);
    if (last === null || last <= line) {
      return null;
    }
    return [this.lineEnd(line), this.lineEnd(last)];
  }

  private sectionEnd(line: number, level: number): number {
    let last = line;
    for (let at = line + 1; at < this.lines.length; at++) {
      const k = this.record(at).kind;
      if (k.t === "heading" && k.level <= level) {
        break;
      }
      if (k.t !== "blank") {
        last = at;
      }
    }
    return last;
  }

  private blockEnd(line: number): number | null {
    const count = this.lines.length;
    const kindAt = (at: number): LineKind => this.record(at).kind;
    const previous = line > 0 ? kindAt(line - 1) : null;
    const k = kindAt(line);
    if (k.t === "listItem" || k.t === "task") {
      const depth = this.record(line).depth;
      let last = line;
      for (let at = line + 1; at < count; at++) {
        const r = this.record(at);
        let inside: boolean;
        if (r.kind.t === "blank") {
          continue;
        } else if (r.kind.t === "listItem" || r.kind.t === "task") {
          inside = r.depth > depth;
        } else {
          inside = r.carry.lists.cols.length >= depth;
        }
        if (!inside) {
          break;
        }
        last = at;
      }
      return last;
    }
    if (k.t === "quote" && (previous === null || previous.t !== "quote")) {
      let last = line;
      while (last + 1 < count && (kindAt(last + 1).t === "quote" || kindAt(last + 1).t === "paragraph")) {
        last += 1;
      }
      return last;
    }
    if (k.t === "fenceOpen") {
      let last = line;
      while (last + 1 < count) {
        last += 1;
        if (kindAt(last).t === "fenceClose") {
          break;
        }
      }
      return last;
    }
    if (k.t === "tableRow") {
      const block = this.tableOf(line);
      if (block === null) {
        return null;
      }
      return block.first === line ? block.last : null;
    }
    if ((k.t === "paragraph" || k.t === "embed") && (previous === null || ["blank", "heading", "fenceClose", "rule"].includes(previous.t))) {
      let last = line;
      while (last + 1 < count && (kindAt(last + 1).t === "paragraph" || kindAt(last + 1).t === "embed")) {
        last += 1;
      }
      return last;
    }
    return null;
  }

  foldOn(line: number): [number, number] | null {
    if (this.folds.length === 0) {
      return null;
    }
    const from = this.lineStart(line);
    const to = this.lineEnd(line);
    let best: [number, number] | null = null;
    for (const f of this.folds) {
      if (f[0] >= from && f[0] <= to && (best === null || f[0] < best[0] || (f[0] === best[0] && f[1] < best[1]))) {
        best = f;
      }
    }
    return best === null ? null : [best[0], best[1]];
  }

  hiddenBy(line: number): [number, number] | null {
    if (this.folds.length === 0) {
      return null;
    }
    const start = this.lineStart(line);
    let found: [number, number] | null = null;
    for (const [from, to] of this.folds) {
      if (start > from && start <= to) {
        const span: [number, number] = [this.doc.charToLine(from), this.doc.charToLine(to)];
        if (found === null || span[0] < found[0]) {
          found = span;
        }
      }
    }
    return found;
  }

  shownFrom(lineIn: number): number | null {
    let line = lineIn;
    while (line < this.lines.length) {
      const h = this.hiddenBy(line);
      if (h === null) {
        return line;
      }
      line = h[1] + 1;
    }
    return null;
  }

  shownUpto(lineIn: number): number {
    let line = lineIn;
    for (;;) {
      const h = this.hiddenBy(line);
      if (h === null) {
        return line;
      }
      line = h[0];
    }
  }

  private sortFolds(): void {
    this.folds.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  }

  private hasFold(range: [number, number]): boolean {
    return this.folds.some((f) => f[0] === range[0] && f[1] === range[1]);
  }

  private addFold(range: [number, number]): void {
    if (!this.hasFold(range)) {
      this.folds.push(range);
      this.sortFolds();
    }
    this.clampTop();
  }

  private removeFold(range: [number, number]): void {
    this.folds = this.folds.filter((f) => !(f[0] === range[0] && f[1] === range[1]));
    this.clampTop();
  }

  foldAtCaret(): boolean {
    const range = this.foldable(this.doc.charToLine(this.sel.head));
    if (range === null) {
      return false;
    }
    this.addFold(range);
    return true;
  }

  unfoldAtCaret(): boolean {
    const range = this.foldOn(this.doc.charToLine(this.sel.head));
    if (range === null) {
      return false;
    }
    this.removeFold(range);
    return true;
  }

  toggleFold(line: number): boolean {
    const on = this.foldOn(line);
    if (on !== null) {
      this.removeFold(on);
      return true;
    }
    const range = this.foldable(line);
    if (range === null) {
      return false;
    }
    this.addFold(range);
    return true;
  }

  foldAll(): boolean {
    let line = 0;
    let any = false;
    while (line < this.lines.length) {
      const range = this.foldable(line);
      if (range !== null) {
        if (!this.hasFold(range)) {
          this.folds.push(range);
        }
        any = true;
        line = this.doc.charToLine(range[1]) + 1;
      } else {
        line += 1;
      }
    }
    this.sortFolds();
    const head = this.sel.head;
    const hit = this.folds.find(([from, to]) => head > from && head <= to);
    if (hit !== undefined) {
      this.sel = caret(hit[0]);
    }
    this.clampTop();
    this.ensureCaretVisible();
    return any;
  }

  unfoldAll(): boolean {
    const any = this.folds.length > 0;
    this.folds = [];
    this.clampTop();
    return any;
  }

  foldMark(line: number): boolean | null {
    if (this.foldOn(line) !== null) {
      return true;
    }
    return this.foldable(line) === null ? null : false;
  }

  lineAtRow(y: number): number | null {
    const hit = this.hitAtCell(0, y);
    return hit.below ? null : hit.at.line;
  }

  static placeholderX(layout: Layout): number {
    let last = 0;
    for (let i = layout.rows.length - 1; i >= 0; i--) {
      if (!(layout.rows[i]?.virt ?? true)) {
        last = i;
        break;
      }
    }
    return layout.rowWidth(last) + 1;
  }

  unfoldAtCell(x: number, y: number): boolean {
    const hit = this.hitAtCell(x, y);
    if (hit.below) {
      return false;
    }
    const range = this.foldOn(hit.at.line);
    if (range === null) {
      return false;
    }
    const layout = this.layout(hit.at.line);
    let last = 0;
    for (let i = layout.rows.length - 1; i >= 0; i--) {
      if (!(layout.rows[i]?.virt ?? true)) {
        last = i;
        break;
      }
    }
    if (hit.at.row !== last || x !== EditorCore.placeholderX(layout)) {
      return false;
    }
    this.removeFold(range);
    return true;
  }

  mapFolds(at: number, remove: number, insert: number): void {
    if (this.folds.length === 0) {
      return;
    }
    const end = at + remove;
    this.folds = this.folds.filter(([from, to]) => remove === 0 || !(from < end && to > at));
    this.folds = this.folds.map(([from, to]): [number, number] => [mapPos(from, at, remove, insert, 1), mapPos(to, at, remove, insert, -1)]);
    this.folds = this.folds.filter(([from, to]) => from < to);
    this.sortFolds();
    this.folds = this.folds.filter((f, i) => {
      const prev = this.folds[i - 1];
      return prev === undefined || prev[0] !== f[0] || prev[1] !== f[1];
    });
  }

  settleFolds(): void {
    if (this.folds.length === 0) {
      return;
    }
    const head = this.sel.head;
    const before = this.folds.length;
    this.folds = this.folds.filter(([from, to]) => !(head > from && head <= to));
    if (this.folds.length !== before) {
      this.clampTop();
    }
  }

  skipFolds(headIn: number, forward: boolean): number {
    let head = headIn;
    for (;;) {
      const hit = this.folds.find(([from, to]) => head > from && head <= to);
      if (hit === undefined) {
        break;
      }
      const [from, to] = hit;
      head = forward && to < this.doc.lenChars() ? to + 1 : from;
      if (!forward || head === from) {
        break;
      }
    }
    return head;
  }

  locate(pos: number, stickEnd: boolean): [RowPos, number] {
    const line = this.doc.charToLine(pos);
    const offset = pos - this.lineStart(line);
    const layout = this.layout(line);
    const row = layout.rowOf(offset, stickEnd);
    return [{ line, row }, layout.colOf(row, offset)];
  }

  displayStep(fromIn: number, down: boolean, goalIn: number | null): [number, number] | null {
    const from = Math.min(fromIn, this.doc.lenChars());
    const stick = this.sel.head === from && this.stickEnd;
    const [at, col] = this.locate(from, stick);
    const goal = goalIn ?? col;
    const target = this.caretRowOffset(at, down ? 1 : -1);
    if (rowEq(target, at)) {
      return null;
    }
    const [offset, atWrap] = this.offsetInRow(target, goal);
    const rowStart = this.lineStart(target.line) + this.layout(target.line).row(target.row).start;
    return [atWrap && offset > rowStart ? offset - 1 : offset, goal];
  }

  lineEdgeOffset(lineIn: number, last: boolean, goal: number): number {
    const line = Math.min(lineIn, this.lines.length - 1);
    const layout = this.layout(line);
    const rows: number[] = [];
    layout.rows.forEach((r, i) => {
      if (!r.virt) {
        rows.push(i);
      }
    });
    const row = (last ? rows[rows.length - 1] : rows[0]) ?? 0;
    const start = this.lineStart(line) + layout.row(row).start;
    const [offset, atWrap] = this.offsetInRow({ line, row }, goal);
    return atWrap && offset > start ? offset - 1 : offset;
  }

  caretOnFirstRow(): boolean {
    const [at] = this.locate(this.sel.head, this.stickEnd);
    return at.line === 0 && at.row === 0;
  }

  rowBefore(at: RowPos): RowPos | null {
    if (at.row > 0) {
      return { line: at.line, row: at.row - 1 };
    }
    if (at.line === 0) {
      return null;
    }
    const line = this.shownUpto(at.line - 1);
    return { line, row: this.layout(line).rows.length - 1 };
  }

  rowAfter(at: RowPos): RowPos | null {
    if (at.row + 1 < this.layout(at.line).rows.length) {
      return { line: at.line, row: at.row + 1 };
    }
    const line = this.shownFrom(at.line + 1);
    return line === null ? null : { line, row: 0 };
  }

  rowOffset(atIn: RowPos, count: number): RowPos {
    let at = atIn;
    const n = Math.abs(count);
    for (let i = 0; i < n; i++) {
      const next = count < 0 ? this.rowBefore(at) : this.rowAfter(at);
      if (next === null) {
        break;
      }
      at = next;
    }
    return at;
  }

  private isVirtualRow(at: RowPos): boolean {
    return this.layout(at.line).row(at.row).virt;
  }

  caretRowOffset(atIn: RowPos, count: number): RowPos {
    let at = atIn;
    const n = Math.abs(count);
    for (let i = 0; i < n; i++) {
      let next = at;
      for (;;) {
        const step = count < 0 ? this.rowBefore(next) : this.rowAfter(next);
        if (step === null) {
          return at;
        }
        if (this.isVirtualRow(step)) {
          next = step;
        } else {
          at = step;
          break;
        }
      }
    }
    return at;
  }

  offsetInRow(at: RowPos, col: number): [number, boolean] {
    const hit = this.hitInRow(at, col);
    return [hit.offset, hit.sticks];
  }

  hitInRow(at: RowPos, col: number): Hit {
    const layout = this.layout(at.line);
    const start = this.lineStart(at.line);
    const [offset, seg] = layout.offsetAt(at.row, col);
    const row = layout.row(at.row);
    const next = layout.rows[at.row + 1];
    const wrapsOn = next !== undefined && !next.virt;
    let checkbox: [boolean, number, number] | null = null;
    if (seg !== null && seg.glyph !== null && seg.glyph.t === "checkbox") {
      checkbox = [seg.glyph.checked, start + seg.start, start + seg.end];
    }
    const link = seg !== null ? this.renderedLink(at.line, offset) : null;
    let embed: { note: string | null } | null = null;
    const block = layout.embed;
    if (block !== null && at.row >= block.head) {
      embed = { note: at.row === block.head ? block.note : null };
    }
    return {
      offset: start + offset,
      sticks: !row.virt && offset === row.end && wrapsOn && layout.table === null,
      checkbox,
      link,
      at,
      below: false,
      embed,
    };
  }

  clampTop(): void {
    const line = this.shownUpto(Math.min(this.top.line, this.lines.length - 1));
    this.top = { line, row: Math.min(this.top.row, this.layout(line).rows.length - 1) };
  }

  private maxTop(): RowPos {
    const lastLine = this.shownUpto(this.lines.length - 1);
    const last = { line: lastLine, row: this.layout(lastLine).rows.length - 1 };
    const below = this.pastEnd ? Math.trunc((this.height - 1) / 2) : 0;
    return this.rowOffset(last, -(this.height - 1 - below));
  }

  private margin(): number {
    if (this.scrolloffHeld) {
      return 0;
    }
    return Math.min(this.scrolloffRows, Math.floor(Math.max(0, this.height - 1) / 2));
  }

  cursorLines(): [number, number] {
    this.clampTop();
    const margin = this.margin();
    const first = this.top.line === 0 && this.top.row === 0 ? this.top : this.rowOffset(this.top, margin);
    const firstLine = first.row > 0 && !rowEq(first, this.top) ? first.line + 1 : first.line;
    const bottom = this.rowOffset(this.top, this.height - 1 - margin);
    const lastLine = this.shownUpto(this.lines.length - 1);
    const endsLine = bottom.row + 1 >= this.layout(bottom.line).rows.length;
    const last = bottom.line === lastLine || endsLine ? bottom.line : Math.max(0, bottom.line - 1);
    if (firstLine > last) {
      return this.visibleLines();
    }
    return [firstLine, last];
  }

  scrollLine(): number {
    return this.top.line;
  }

  setScrollLine(lineIn: number): void {
    const line = Math.min(lineIn, this.lines.length - 1);
    this.top = rowMin({ line, row: 0 }, this.maxTop());
  }

  scrollBy(rows: number): void {
    this.clampTop();
    this.top = rowMin(this.rowOffset(this.top, rows), this.maxTop());
  }

  jump(at: number): void {
    this.setSelection(caret(at));
    const [c] = this.locate(this.sel.head, this.stickEnd);
    this.top = rowMin(c, this.maxTop());
  }

  keepCursorVisible(): void {
    this.ensureCaretVisible();
  }

  holdScrolloff(held: boolean): void {
    this.scrolloffHeld = held;
  }

  visibleLines(): [number, number] {
    this.clampTop();
    let at = this.top;
    for (let i = 1; i < this.height; i++) {
      const next = this.rowAfter(at);
      if (next === null) {
        break;
      }
      at = next;
    }
    return [this.top.line, at.line];
  }

  lineViewport(): [number, number] {
    const [top, bottom] = this.visibleLines();
    const count = bottom - top + 1;
    const lastLine = this.shownUpto(this.lines.length - 1);
    return bottom === lastLine ? [top, Math.max(count, this.height)] : [top, count];
  }

  ensureCaretVisible(): void {
    this.clampTop();
    const head = Math.min(this.cursorAt ?? this.sel.head, this.doc.lenChars());
    const [c] = this.locate(head, this.stickEnd && this.cursorAt === null);
    const margin = this.margin();
    const above = margin === 0 ? c : this.rowOffset(c, -margin);
    if (rowCmp(above, this.top) < 0) {
      this.top = above;
      return;
    }
    const room = this.height - margin;
    let visible = false;
    if (c.line - this.top.line < room || this.folds.length > 0) {
      let at = this.top;
      for (let i = 0; i < room; i++) {
        if (rowEq(at, c)) {
          visible = true;
          break;
        }
        const next = this.rowAfter(at);
        if (next === null) {
          break;
        }
        at = next;
      }
    }
    if (!visible) {
      this.top = this.rowOffset(c, -(this.height - 1 - margin));
      this.top = rowMin(this.top, this.maxTop());
    }
  }

  hitAtCell(x: number, y: number): Hit {
    this.clampTop();
    let at = this.top;
    if (y < 0) {
      at = this.rowOffset(at, y);
    } else {
      for (let i = 0; i < y; i++) {
        const next = this.rowAfter(at);
        if (next === null) {
          return { offset: this.doc.lenChars(), sticks: false, checkbox: null, link: null, at, below: true, embed: null };
        }
        at = next;
      }
    }
    return this.hitInRow(at, x);
  }

  private static cellsOf(layout: Layout, row: number, lineStart: number, range: [number, number], withBreak: boolean, width: number): [number, number] | null {
    const info = layout.row(row);
    const [from, to] = range;
    if (info.virt || from >= to) {
      return null;
    }
    const rowFrom = lineStart + info.start;
    const rowTo = lineStart + info.end;
    let start = Math.max(from, rowFrom);
    const end = Math.min(to, rowTo);
    const next = layout.rows[row + 1];
    const lastRow = next === undefined || next.virt;
    const lineBreak = withBreak && lastRow && from <= rowTo && to > rowTo;
    if (start >= end && !lineBreak) {
      return null;
    }
    start = Math.min(start, rowTo);
    const startCol = layout.colOf(row, start - lineStart);
    const endCol = layout.colOf(row, Math.max(end, start) - lineStart) + (lineBreak ? 1 : 0);
    const clip = (c: number): number => Math.min(c, width);
    return endCol > startCol ? [clip(startCol), clip(endCol)] : null;
  }

  view(): View {
    this.clampTop();
    const [c, caretCol] = this.cursorAt !== null ? this.locate(Math.min(this.cursorAt, this.doc.lenChars()), false) : this.locate(this.sel.head, this.stickEnd);
    const selection: [number, number] = [selFrom(this.sel), selTo(this.sel)];
    const width = this.width;
    const showCaret = this.editorMode !== "reading";
    const view: View = { rows: [], cursor: null };
    let at: RowPos | null = this.top;
    while (at !== null && view.rows.length < this.height) {
      const pos: RowPos = at;
      const layout = this.layout(pos.line);
      const lineStart = this.lineStart(pos.line);
      const selected = EditorCore.cellsOf(layout, pos.row, lineStart, selection, true, width);
      const info = layout.row(pos.row);
      let matches: Array<[number, number]> = [];
      if (this.find !== null && !info.virt) {
        matches = this.findMatchesIn(lineStart + info.start, lineStart + info.end)
          .map((r) => EditorCore.cellsOf(layout, pos.row, lineStart, r, false, width))
          .filter((r): r is [number, number] => r !== null);
      }
      let firstText = layout.rows.findIndex((r) => !r.virt);
      if (firstText < 0) {
        firstText = 0;
      }
      let lastText = 0;
      for (let i = layout.rows.length - 1; i >= 0; i--) {
        if (!(layout.rows[i]?.virt ?? true)) {
          lastText = i;
          break;
        }
      }
      const hasFold = this.foldOn(pos.line) !== null;
      const fold = pos.row === firstText && hasFold ? true : null;
      const folded = pos.row === lastText && hasFold;
      if (rowEq(pos, c) && showCaret) {
        view.cursor = [Math.min(caretCol, width - 1), view.rows.length];
      }
      view.rows.push({ line: pos.line, row: pos.row, kind: this.record(pos.line).kind, layout, selected, matches, fold, folded });
      at = this.rowAfter(pos);
    }
    return view;
  }

  findSet(query: string): void {
    this.find = { query, needle: Array.from(query).map(foldChar), matches: [], revision: -1 };
    this.refreshFind();
  }

  findClose(): void {
    this.find = null;
  }

  findQuery(): string | null {
    return this.find === null ? null : this.find.query;
  }

  findStatus(): [number, number] | null {
    const f = this.find;
    if (f === null) {
      return null;
    }
    const from = selFrom(this.sel);
    let current = -1;
    for (let i = f.matches.length - 1; i >= 0; i--) {
      const m = f.matches[i];
      if (m !== undefined && m[0] <= from && m[1] >= from) {
        current = i;
        break;
      }
    }
    return [current < 0 ? 0 : current + 1, f.matches.length];
  }

  findMatchesIn(from: number, to: number): Array<[number, number]> {
    const f = this.find;
    if (f === null) {
      return [];
    }
    let first = 0;
    while (first < f.matches.length && (f.matches[first]?.[1] ?? 0) <= from) {
      first++;
    }
    let last = first;
    while (last < f.matches.length && (f.matches[last]?.[0] ?? 0) < to) {
      last++;
    }
    return f.matches.slice(first, Math.max(last, first));
  }

  findNext(): boolean {
    this.refreshFind();
    const f = this.find;
    if (f === null) {
      return false;
    }
    const to = selTo(this.sel);
    return this.selectMatch(f.matches.find((r) => r[0] >= to) ?? f.matches[0] ?? null);
  }

  findPrev(): boolean {
    this.refreshFind();
    const f = this.find;
    if (f === null) {
      return false;
    }
    const from = selFrom(this.sel);
    const prev = [...f.matches].reverse().find((r) => r[1] <= from) ?? f.matches[f.matches.length - 1] ?? null;
    return this.selectMatch(prev);
  }

  private selectMatch(range: [number, number] | null): boolean {
    if (range === null) {
      return false;
    }
    this.sel = { anchor: range[0], head: range[1] };
    this.stickEnd = false;
    this.afterMotion(false);
    this.ensureCaretVisible();
    return true;
  }

  refreshFind(): void {
    const f = this.find;
    if (f === null || f.revision === this.rev) {
      return;
    }
    f.revision = this.rev;
    f.matches = [];
    if (f.needle.length === 0) {
      return;
    }
    const needle = f.needle;
    let lineStart = 0;
    const count = this.doc.lenLines();
    for (let l = 0; l < count; l++) {
      const folded = Array.from(this.doc.line(l)).map(foldChar);
      const lastStart = Math.max(0, folded.length - needle.length);
      let at = 0;
      while (at <= lastStart && at + needle.length <= folded.length) {
        let hit = true;
        for (let k = 0; k < needle.length; k++) {
          if (folded[at + k] !== needle[k]) {
            hit = false;
            break;
          }
        }
        if (hit) {
          f.matches.push([lineStart + at, lineStart + at + needle.length]);
          at += needle.length;
        } else {
          at += 1;
        }
      }
      lineStart += folded.length;
    }
  }

  wholeLines(from: number, to: number): [number, number] {
    const len = this.doc.lenChars();
    const first = this.doc.charToLine(Math.min(from, len));
    const last = this.doc.charToLine(Math.min(to, len));
    return [this.lineStart(first), this.lineStart(last) + this.lineLen(last)];
  }

  lineOf(offset: number): number {
    return this.doc.charToLine(Math.min(offset, this.doc.lenChars()));
  }

  textOf(from: number, to: number): string {
    if (from > to || to > this.doc.lenChars()) {
      return "";
    }
    return this.doc.slice(from, to);
  }

  replaceRange(from: number, to: number, textIn: string, nowMs: number): boolean {
    if (from > to || to > this.doc.lenChars()) {
      return false;
    }
    const text = normalizeNewlines(textIn);
    const inserted = charLen(text);
    const map = (at: number): number => (at <= from ? at : at >= to ? at - (to - from) + inserted : from + inserted);
    const after = { anchor: map(this.sel.anchor), head: map(this.sel.head) };
    this.pendingClosers = [];
    this.history.seal();
    this.edit([[from, to - from, text]], after, "other", nowMs);
    this.history.seal();
    this.ensureCaretVisible();
    this.refreshFind();
    return true;
  }
}

function recordEq(a: LineRecord, b: LineRecord): boolean {
  return (
    kindEq(a.kind, b.kind) &&
    a.depth === b.depth &&
    a.words === b.words &&
    a.table === b.table &&
    a.carry.comment === b.carry.comment &&
    a.carry.blank === b.carry.blank &&
    a.carry.fence.marker === b.carry.fence.marker &&
    a.carry.fence.len === b.carry.fence.len &&
    a.carry.lists.cols.join(",") === b.carry.lists.cols.join(",") &&
    a.carry.quoted.cols.join(",") === b.carry.quoted.cols.join(",")
  );
}

export function sameGlyphSeg(a: Seg, b: Seg): boolean {
  return a.glyph === null || b.glyph === null ? a.glyph === b.glyph : glyphEq(a.glyph, b.glyph);
}
