import type { Buffer, Edit } from "./buffer";
import { Doc, NUL, comparePos, isBlank, pos, type Pos } from "./doc";
import { MAXCOL, coladvance, isRegOneMotion, type MotionResult, type Vim } from "./engine";
import { beginInsertAt } from "./insert";
import { endWord } from "./motion";
import { isJump, type Action, type Force, type InsertCmd, type Motion, type Op, type Target } from "./parse";
import { LINEWISE, CHARWISE, block, register, type Register } from "./registers";
import { charLen } from "../rope";

export type Shape = { t: "char"; inclusive: boolean } | { t: "line" } | { t: "block"; left: number; right: number };

export type Region = { start: Pos; end: Pos; shape: Shape; visual: boolean };

function cp(p: Pos): Pos {
  return { line: p.line, col: p.col };
}

function regionLines(r: Region): number {
  return r.end.line - r.start.line + 1;
}

function edit(at: number, remove: number, insert: string): Edit {
  return { at, remove, insert };
}

function leadingBlanks(cs: string[]): number {
  let n = 0;
  while (n < cs.length && isBlank(cs[n] ?? "")) {
    n++;
  }
  return n;
}

export function operator(
  v: Vim,
  buf: Buffer,
  op: Op,
  force: Force | null,
  target: Target,
  reg: string | null,
  count: number | null,
): void {
  if (op === "yank") {
    v.cancelDot();
  }
  const doc = new Doc(buf.rope());
  const n = Math.max(1, count ?? 1);
  const cur = cp(v.cursor);
  let regOne = false;
  let start: Pos;
  let end: Pos;
  let shape: Shape;
  let noAdjust = false;
  if (target.t === "line") {
    if (n > 1 && cur.line >= doc.lastLine()) {
      v.cancelDot();
      v.fail();
      return;
    }
    const e = Math.min(cur.line + n - 1, doc.lastLine());
    start = op === "yank" ? cur : pos(cur.line, firstNonBlankFix(doc, cur.line));
    end = pos(e, cur.col);
    shape = { t: "line" };
  } else if (target.t === "object") {
    const sel = v.object(doc, target.object, target.include, n, null);
    if (sel === null) {
      v.cancelDot();
      v.fail();
      return;
    }
    start = sel.start === null ? cur : cp(sel.start);
    end = cp(sel.cursor);
    shape = sel.linewise ? { t: "line" } : { t: "char", inclusive: sel.inclusive };
  } else {
    let m: Motion = target.m;
    let cwEnd = false;
    let cwBig = false;
    if (op === "change" && m.t === "wordFwd") {
      const c = doc.ch(cur);
      if (c !== NUL && !isBlank(c)) {
        cwEnd = true;
        cwBig = m.big;
        m = { t: "wordEnd", big: m.big };
        const p = cp(cur);
        if (!endWord(doc, p, n, cwBig, true, false)) {
          v.cancelDot();
          v.fail();
          return;
        }
      }
    }
    if (isJump(m)) {
      v.setPcmark();
    }
    regOne = isRegOneMotion(m);
    let r: MotionResult | null;
    if (cwEnd) {
      const p = cp(cur);
      endWord(doc, p, n, cwBig, true, false);
      r = { pos: p, kind: "inclusive", curswant: { t: "col" }, noAdjust: false };
    } else {
      r = v.evalMotion(doc, m, count, true);
    }
    if (r === null) {
      v.cancelDot();
      v.fail();
      return;
    }
    const p = cp(r.pos);
    if (r.curswant.t === "keep") {
      p.col = coladvance(doc, p.line, v.curswant, false);
    }
    shape = r.kind === "linewise" ? { t: "line" } : { t: "char", inclusive: r.kind === "inclusive" };
    start = cur;
    end = p;
    noAdjust = r.noAdjust;
  }
  if (comparePos(start, end) > 0) {
    const t = start;
    start = end;
    end = t;
  }
  start = cp(start);
  end = cp(end);
  if (force === "line") {
    shape = { t: "line" };
  } else if (force === "char") {
    if (shape.t === "line") {
      shape = { t: "char", inclusive: false };
    } else if (shape.t === "char") {
      shape = { t: "char", inclusive: !shape.inclusive };
    }
  }
  if (shape.t === "char" && !shape.inclusive && !noAdjust && end.col === 0 && end.line > start.line) {
    end.line -= 1;
    if (doc.firstNonBlank(start.line) >= start.col) {
      shape = { t: "line" };
    } else {
      const len = doc.len(end.line);
      end.col = len;
      if (len > 0) {
        end.col = len - 1;
        shape = { t: "char", inclusive: true };
      }
    }
  }
  if (op === "delete" && force === null && shape.t === "char" && end.line > start.line) {
    const cs = doc.lineChars(end.line);
    let k = end.col + (shape.inclusive && end.col < cs.length ? 1 : 0);
    while (k < cs.length && isBlank(cs[k] ?? "")) {
      k += 1;
    }
    if (k >= cs.length && doc.firstNonBlank(start.line) >= start.col) {
      shape = { t: "line" };
    }
  }
  doOperator(v, buf, op, reg, { start, end, shape, visual: false }, n, regOne);
}

export function doOperator(v: Vim, buf: Buffer, op: Op, reg: string | null, region: Region, count: number, regOne: boolean): void {
  switch (op) {
    case "delete":
      deleteRegion(v, buf, reg, region, regOne, false);
      v.finishDot();
      break;
    case "change":
      changeRegion(v, buf, reg, region, regOne);
      break;
    case "yank":
      yankRegion(v, buf, reg, region);
      break;
    case "shiftLeft":
    case "shiftRight": {
      const amount = region.visual ? count : 1;
      v.cursor = cp(region.start);
      if (region.shape.t === "block") {
        shiftBlock(v, buf, region, region.shape.left, op === "shiftRight", amount);
      } else {
        shiftLines(v, buf, region.start.line, region.end.line, op === "shiftRight", amount);
      }
      v.finishDot();
      break;
    }
    case "lower":
    case "upper":
    case "tilde":
      caseRegion(v, buf, region, op);
      v.finishDot();
      break;
    case "join":
    case "joinNoSpace": {
      const lines = Math.max(2, regionLines(region));
      const doc = new Doc(buf.rope());
      if (region.start.line + lines - 1 > doc.lastLine()) {
        v.fail();
      } else {
        v.cursor = pos(region.start.line, v.cursor.col);
        joinLines(v, buf, region.start.line, lines, op === "join");
      }
      v.finishDot();
      break;
    }
  }
  if (v.state.t !== "insert" && v.state.t !== "replace") {
    v.curswant = v.cursor.col;
  }
  const doc = new Doc(buf.rope());
  const clamp = (p: Pos): Pos => pos(Math.min(p.line, doc.lastLine()), p.col);
  const end = op === "delete" || op === "change" ? region.start : region.end;
  v.marks.set("[", clamp(region.start));
  v.marks.set("]", clamp(end));
}

export function regionText(doc: Doc, r: Region): Register {
  const shape = r.shape;
  if (shape.t === "line") {
    let text = "";
    for (let l = r.start.line; l <= r.end.line; l++) {
      text += `${doc.line(l)}\n`;
    }
    return register(text, LINEWISE);
  }
  if (shape.t === "char") {
    const [from, to] = charSpan(doc, r.start, r.end, shape.inclusive);
    return register(doc.text(from, to), CHARWISE);
  }
  const rows: string[] = [];
  let width = 0;
  for (let l = r.start.line; l <= r.end.line; l++) {
    const cs = doc.lineChars(l);
    const to = shape.right === MAXCOL ? cs.length : Math.min(shape.right + 1, cs.length);
    const row = shape.left < to ? cs.slice(shape.left, to).join("") : "";
    width = Math.max(width, charLen(row));
    rows.push(row);
  }
  const w = shape.right === MAXCOL ? width : shape.right + 1 - shape.left;
  return register(rows.join("\n"), block(w));
}

export function deleteRegion(v: Vim, buf: Buffer, reg: string | null, r: Region, regOne: boolean, change: boolean): void {
  const doc = new Doc(buf.rope());
  const shape = r.shape;
  if (shape.t === "char") {
    if (r.start.line === r.end.line && doc.isEmptyLine(r.start.line) && !change) {
      return;
    }
    const [from, to] = charSpan(doc, r.start, r.end, shape.inclusive);
    if (from === to) {
      v.cursor = cp(r.start);
      v.applyEmpty(buf);
      return;
    }
  }
  const text = regionText(doc, r);
  const multiline = shape.t === "line" || regionLines(r) > 1;
  v.regs.delete(reg, text, multiline, regOne);
  if (shape.t === "char") {
    const [from, to] = charSpan(doc, r.start, r.end, shape.inclusive);
    v.cursor = cp(r.start);
    v.apply(buf, [edit(from, to - from, "")]);
    if (!change) {
      v.clampCursor(new Doc(buf.rope()));
    }
    return;
  }
  if (shape.t === "line") {
    const l1 = r.start.line;
    const l2 = r.end.line;
    if (change) {
      const cs = doc.lineChars(l1);
      const indent = v.options.autoindent ? cs.slice(0, leadingBlanks(cs)).join("") : "";
      const from = doc.lineStart(l1);
      const to = doc.lineStart(l2) + doc.len(l2);
      v.cursor = cp(r.start);
      const col = charLen(indent);
      v.apply(buf, [edit(from, to - from, indent)]);
      v.cursor = pos(l1, col);
      return;
    }
    const total = buf.rope().lenChars();
    let from: number;
    let to: number;
    if (l2 < doc.lastLine()) {
      from = doc.lineStart(l1);
      to = doc.lineStart(l2 + 1);
    } else if (l1 > 0) {
      from = doc.lineStart(l1) - 1;
      to = total;
    } else {
      from = 0;
      to = total;
    }
    v.cursor = cp(r.start);
    v.apply(buf, [edit(from, to - from, "")]);
    const after = new Doc(buf.rope());
    const line = Math.min(l1, after.lastLine());
    v.cursor = pos(line, firstNonBlankFix(after, line));
    v.curswant = v.cursor.col;
    return;
  }
  const edits: Edit[] = [];
  for (let l = r.end.line; l >= r.start.line; l--) {
    const len = doc.len(l);
    if (shape.left >= len) {
      continue;
    }
    const to = shape.right === MAXCOL ? len : Math.min(shape.right + 1, len);
    edits.push(edit(doc.lineStart(l) + shape.left, to - shape.left, ""));
  }
  v.cursor = pos(r.start.line, shape.left);
  v.apply(buf, edits);
  if (!change) {
    v.clampCursor(new Doc(buf.rope()));
    v.curswant = v.cursor.col;
  }
}

function changeRegion(v: Vim, buf: Buffer, reg: string | null, r: Region, regOne: boolean): void {
  const doc = new Doc(buf.rope());
  const hadIndent = r.shape.t === "line" && v.options.autoindent && doc.firstNonBlank(r.start.line) > 0;
  if (r.shape.t === "block") {
    const left = r.shape.left;
    deleteRegion(v, buf, reg, r, regOne, true);
    v.cursor = pos(r.start.line, left);
    beginInsertAt(v, cp(v.cursor), 1, false);
    if (v.insert !== null) {
      v.insert.block = { from: r.start.line + 1, to: r.end.line, col: left, append: false, left };
    }
    return;
  }
  deleteRegion(v, buf, reg, r, regOne, true);
  const at = cp(v.cursor);
  beginInsertAt(v, at, 1, false);
  if (hadIndent && v.insert !== null) {
    v.insert.aiLine = at.line;
  }
}

export function yankRegion(v: Vim, buf: Buffer, reg: string | null, r: Region): void {
  const doc = new Doc(buf.rope());
  v.regs.yank(reg, regionText(doc, r));
  v.cursor = r.shape.t === "block" ? pos(r.start.line, r.shape.left) : cp(r.start);
  v.clampCursor(doc);
  if (r.shape.t !== "line" || r.visual) {
    v.curswant = v.cursor.col;
  }
}

export function shiftLines(v: Vim, buf: Buffer, l1: number, l2: number, right: boolean, amount: number): void {
  const doc = new Doc(buf.rope());
  const sw = Math.max(1, v.options.shiftwidth);
  const edits: Edit[] = [];
  for (let l = l2; l >= l1; l--) {
    const cs = doc.lineChars(l);
    if (cs.length === 0) {
      continue;
    }
    const ws = leadingBlanks(cs);
    const width = indentWidth(cs.slice(0, ws), v.options.tabstop);
    const next = right ? width + sw * amount : Math.max(0, width - sw * amount);
    if (next === width && !(right && ws === cs.length)) {
      continue;
    }
    edits.push(edit(doc.lineStart(l), ws, indentString(v, next)));
  }
  if (v.cursor.line !== l1) {
    v.cursor = pos(l1, v.cursor.col);
  }
  v.apply(buf, edits);
  const after = new Doc(buf.rope());
  v.cursor = pos(l1, firstNonBlankFix(after, l1));
  v.curswant = v.cursor.col;
}

function shiftBlock(v: Vim, buf: Buffer, r: Region, left: number, right: boolean, amount: number): void {
  const doc = new Doc(buf.rope());
  const n = Math.max(1, v.options.shiftwidth) * amount;
  const edits: Edit[] = [];
  for (let l = r.end.line; l >= r.start.line; l--) {
    const cs = doc.lineChars(l);
    if (cs.length <= left) {
      continue;
    }
    const at = doc.lineStart(l) + left;
    if (right) {
      edits.push(edit(at, 0, " ".repeat(n)));
    } else {
      const blanks = Math.min(leadingBlanks(cs.slice(left)), n);
      if (blanks > 0) {
        edits.push(edit(at, blanks, ""));
      }
    }
  }
  v.apply(buf, edits);
  v.cursor = pos(r.start.line, left);
  v.clampCursor(new Doc(buf.rope()));
  v.curswant = v.cursor.col;
}

export function indentString(v: Vim, width: number): string {
  if (v.options.expandtab) {
    return " ".repeat(width);
  }
  const ts = Math.max(1, v.options.tabstop);
  return "\t".repeat(Math.floor(width / ts)) + " ".repeat(width % ts);
}

function one(c: string, converted: string): string {
  return Array.from(converted).length === 1 ? converted : c;
}

function convertCase(c: string, op: Op): string {
  if (op === "upper") {
    return one(c, c.toUpperCase());
  }
  if (op === "lower") {
    return one(c, c.toLowerCase());
  }
  if (/^\p{Lowercase}$/u.test(c)) {
    return one(c, c.toUpperCase());
  }
  if (/^\p{Uppercase}$/u.test(c)) {
    return one(c, c.toLowerCase());
  }
  return c;
}

function caseRegion(v: Vim, buf: Buffer, r: Region, op: Op): void {
  const doc = new Doc(buf.rope());
  const edits: Edit[] = [];
  const pushSpan = (from: number, to: number): void => {
    if (from >= to) {
      return;
    }
    const old = doc.text(from, to);
    const next = Array.from(old)
      .map((c) => convertCase(c, op))
      .join("");
    if (next !== old) {
      edits.push(edit(from, to - from, next));
    }
  };
  const shape = r.shape;
  if (shape.t === "char") {
    const [from, to] = charSpan(doc, r.start, r.end, shape.inclusive);
    pushSpan(from, to);
  } else if (shape.t === "line") {
    pushSpan(doc.lineStart(r.start.line), doc.lineStart(r.end.line) + doc.len(r.end.line));
  } else {
    for (let l = r.end.line; l >= r.start.line; l--) {
      const len = doc.len(l);
      const to = shape.right === MAXCOL ? len : Math.min(shape.right + 1, len);
      if (shape.left < to) {
        pushSpan(doc.lineStart(l) + shape.left, doc.lineStart(l) + to);
      }
    }
  }
  edits.sort((a, b) => b.at - a.at);
  v.cursor = shape.t === "block" ? pos(r.start.line, shape.left) : cp(r.start);
  v.apply(buf, edits);
  v.clampCursor(new Doc(buf.rope()));
  v.curswant = v.cursor.col;
}

export function joinLines(v: Vim, buf: Buffer, line: number, count: number, spaces: boolean): void {
  const doc = new Doc(buf.rope());
  const result: string[] = doc.lineChars(line);
  let col = 0;
  for (let l = line + 1; l < line + count; l++) {
    let rest = doc.lineChars(l);
    let sp = 0;
    if (spaces) {
      rest = rest.slice(leadingBlanks(rest));
      const end1 = result[result.length - 1];
      if (rest.length > 0 && rest[0] !== ")" && result.length > 0 && end1 !== "\t") {
        if (end1 !== " ") {
          sp += 1;
        }
        if (v.options.joinspaces && (end1 === "." || end1 === "!" || end1 === "?")) {
          sp += 1;
        }
      }
    }
    col = result.length;
    for (let i = 0; i < sp; i++) {
      result.push(" ");
    }
    result.push(...rest);
  }
  const from = doc.lineStart(line);
  const to = doc.lineStart(line + count - 1) + doc.len(line + count - 1);
  v.apply(buf, [edit(from, to - from, result.join(""))]);
  const after = new Doc(buf.rope());
  v.cursor = pos(line, Math.min(col, after.maxCol(line)));
  v.curswant = v.cursor.col;
}

export function joinCmd(v: Vim, buf: Buffer, count: number | null, spaces: boolean): void {
  const doc = new Doc(buf.rope());
  let n = Math.max(2, count ?? 2);
  if (v.cursor.line + n - 1 > doc.lastLine()) {
    if (n <= 2) {
      v.cancelDot();
      v.fail();
      return;
    }
    n = doc.lastLine() - v.cursor.line + 1;
  }
  joinLines(v, buf, v.cursor.line, n, spaces);
}

export function shorthand(v: Vim, buf: Buffer, action: Action, reg: string | null, count: number | null): void {
  let op: Op;
  let target: Target;
  switch (action.t) {
    case "deleteChar":
      op = "delete";
      target = { t: "motion", m: { t: "right" } };
      break;
    case "deleteCharBack":
      op = "delete";
      target = { t: "motion", m: { t: "left" } };
      break;
    case "deleteToEnd":
      op = "delete";
      target = { t: "motion", m: { t: "lineEnd" } };
      break;
    case "changeToEnd":
      op = "change";
      target = { t: "motion", m: { t: "lineEnd" } };
      break;
    case "yankLine":
      op = "yank";
      target = { t: "line" };
      break;
    case "substChar":
      op = "change";
      target = { t: "motion", m: { t: "right" } };
      break;
    default:
      op = "change";
      target = { t: "line" };
  }
  operator(v, buf, op, null, target, reg, count);
  if (op === "delete") {
    v.finishDot();
  }
}

export function visualRegion(v: Vim, doc: Doc, opOnLines: boolean): Region {
  const mode = v.state.t === "visual" ? v.state.mode : "char";
  const ordered = comparePos(v.anchor, v.cursor) <= 0;
  const a = cp(ordered ? v.anchor : v.cursor);
  const b = cp(ordered ? v.cursor : v.anchor);
  if (mode === "line") {
    const start = ordered ? pos(a.line, 0) : a;
    return { start, end: b, shape: { t: "line" }, visual: true };
  }
  if (mode === "block") {
    const left = Math.min(v.anchor.col, v.cursor.col);
    let right = Math.max(v.anchor.col, v.cursor.col);
    if (v.curswant === MAXCOL) {
      right = MAXCOL;
    }
    return { start: pos(a.line, left), end: pos(b.line, right), shape: { t: "block", left, right }, visual: true };
  }
  let end = b;
  let inclusive = true;
  if (end.col >= doc.len(end.line)) {
    inclusive = false;
    if (!opOnLines && end.line < doc.lastLine()) {
      end = pos(end.line + 1, 0);
    }
  }
  return { start: a, end, shape: { t: "char", inclusive }, visual: true };
}

export function visualOperator(v: Vim, buf: Buffer, op: Op, reg: string | null, count: number | null): void {
  const doc = new Doc(buf.rope());
  const onLines = op === "shiftLeft" || op === "shiftRight" || op === "join" || op === "joinNoSpace";
  const region = visualRegion(v, doc, onLines);
  const n = count ?? 1;
  v.leaveVisual(buf);
  if (op === "yank") {
    v.cancelDot();
  }
  doOperator(v, buf, op, reg, region, n, false);
}

export function visualShorthand(v: Vim, buf: Buffer, action: Action, reg: string | null, count: number | null): void {
  const isBlock = v.state.t === "visual" && v.state.mode === "block";
  if (isBlock && (action.t === "deleteToEnd" || action.t === "changeToEnd")) {
    v.curswant = MAXCOL;
    visualOperator(v, buf, action.t === "deleteToEnd" ? "delete" : "change", reg, count);
    return;
  }
  v.state = { t: "visual", mode: "line" };
  const op: Op = action.t === "yankLine" ? "yank" : action.t === "deleteToEnd" ? "delete" : "change";
  visualOperator(v, buf, op, reg, count);
}

export function visualReplace(v: Vim, buf: Buffer, c: string): void {
  const doc = new Doc(buf.rope());
  const r = visualRegion(v, doc, true);
  v.leaveVisual(buf);
  const edits: Edit[] = [];
  const replace = (from: number, to: number): void => {
    if (from < to) {
      const old = doc.text(from, to);
      const next = Array.from(old)
        .map((x) => (x === "\n" ? x : c))
        .join("");
      edits.push(edit(from, to - from, next));
    }
  };
  const shape = r.shape;
  if (shape.t === "char") {
    const [from, to] = charSpan(doc, r.start, r.end, shape.inclusive);
    replace(from, to);
  } else if (shape.t === "line") {
    replace(doc.lineStart(r.start.line), doc.lineStart(r.end.line) + doc.len(r.end.line));
  } else {
    for (let l = r.end.line; l >= r.start.line; l--) {
      const len = doc.len(l);
      const to = shape.right === MAXCOL ? len : Math.min(shape.right + 1, len);
      if (shape.left < to) {
        replace(doc.lineStart(l) + shape.left, doc.lineStart(l) + to);
      }
    }
  }
  edits.sort((a, b) => b.at - a.at);
  v.cursor = shape.t === "block" ? pos(r.start.line, shape.left) : shape.t === "line" ? pos(r.start.line, 0) : cp(r.start);
  v.apply(buf, edits);
  v.clampCursor(new Doc(buf.rope()));
  v.curswant = v.cursor.col;
}

export function visualInsert(v: Vim, buf: Buffer, kind: InsertCmd): void {
  const doc = new Doc(buf.rope());
  const isBlock = v.state.t === "visual" && v.state.mode === "block";
  const r = visualRegion(v, doc, true);
  const toEnd = v.curswant === MAXCOL;
  v.leaveVisual(buf);
  v.dotBuilding = null;
  if (!isBlock) {
    if (kind === "lineStart") {
      v.cursor = cp(r.start);
      beginInsertAt(v, cp(r.start), 1, false);
    } else {
      const end =
        r.shape.t === "line"
          ? pos(r.end.line, doc.len(r.end.line))
          : pos(r.end.line, Math.min(r.end.col + 1, doc.len(r.end.line)));
      beginInsertAt(v, end, 1, false);
    }
    return;
  }
  if (r.shape.t !== "block") {
    return;
  }
  const { left, right } = r.shape;
  let col: number;
  let append: boolean;
  if (kind === "lineStart") {
    col = left;
    append = false;
  } else if (toEnd) {
    col = MAXCOL;
    append = true;
  } else {
    col = right + 1;
    append = true;
  }
  const line = r.start.line;
  const atCol = col === MAXCOL ? doc.len(line) : col;
  const len = doc.len(line);
  if (append && atCol > len) {
    v.apply(buf, [edit(doc.lineStart(line) + len, 0, " ".repeat(atCol - len))]);
  }
  beginInsertAt(v, pos(line, atCol), 1, false);
  if (v.insert !== null) {
    v.insert.block = { from: line + 1, to: r.end.line, col, append, left };
  }
}

export function put(
  v: Vim,
  buf: Buffer,
  reg: string | null,
  count: number,
  before: boolean,
  cursorAfter: boolean,
  indent: boolean,
): void {
  const r = v.regs.get(reg);
  if (r === null) {
    v.message("E353: Nothing in register");
    v.fail();
    return;
  }
  putReg(v, buf, r, count, before, cursorAfter, indent);
}

export function putReg(
  v: Vim,
  buf: Buffer,
  r: Register,
  count: number,
  before: boolean,
  cursorAfter: boolean,
  indent: boolean,
): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  const kind = r.kind;
  if (kind.t === "char") {
    const text = r.text.repeat(count);
    if (text === "") {
      return;
    }
    const len = doc.len(cur.line);
    const col = before || len === 0 ? Math.min(cur.col, len) : Math.min(cur.col + 1, len);
    const at = doc.lineStart(cur.line) + col;
    v.apply(buf, [edit(at, 0, text)]);
    const after = new Doc(buf.rope());
    const n = charLen(text);
    const end = after.pos(at + n);
    v.marks.set("[", pos(cur.line, col));
    v.marks.set("]", after.pos(at + n - 1));
    if (cursorAfter) {
      v.cursor = end;
    } else if (text.includes("\n")) {
      v.cursor = pos(cur.line, col);
    } else {
      v.cursor = after.pos(at + n - 1);
    }
    if (!cursorAfter) {
      v.clampCursor(after);
    } else {
      v.cursor = pos(v.cursor.line, Math.min(v.cursor.col, after.len(v.cursor.line)));
    }
    v.curswant = v.cursor.col;
    return;
  }
  if (kind.t === "line") {
    const body = r.text.endsWith("\n") ? r.text.slice(0, -1) : r.text;
    let lines = body.split("\n");
    if (indent) {
      const target = doc.firstNonBlank(cur.line);
      const targetW = indentWidth(doc.lineChars(cur.line).slice(0, target), v.options.tabstop);
      const first = Array.from(lines[0] ?? "");
      const firstW = indentWidth(first.slice(0, leadingBlanks(first)), v.options.tabstop);
      const delta = targetW - firstW;
      lines = lines.map((l) => {
        const cs = Array.from(l);
        const ws = leadingBlanks(cs);
        const w = indentWidth(cs.slice(0, ws), v.options.tabstop);
        return indentString(v, Math.max(0, w + delta)) + cs.slice(ws).join("");
      });
    }
    const oneBlock = lines.join("\n");
    let blockText = "";
    for (let i = 0; i < count; i++) {
      if (i > 0) {
        blockText += "\n";
      }
      blockText += oneBlock;
    }
    const added = lines.length * count;
    let at: number;
    let text: string;
    let firstLine: number;
    if (before) {
      at = doc.lineStart(cur.line);
      text = `${blockText}\n`;
      firstLine = cur.line;
    } else if (cur.line < doc.lastLine()) {
      at = doc.lineStart(cur.line + 1);
      text = `${blockText}\n`;
      firstLine = cur.line + 1;
    } else {
      at = buf.rope().lenChars();
      text = `\n${blockText}`;
      firstLine = cur.line + 1;
    }
    v.apply(buf, [edit(at, 0, text)]);
    const after = new Doc(buf.rope());
    v.marks.set("[", pos(firstLine, 0));
    v.marks.set("]", pos(firstLine + added - 1, 0));
    if (cursorAfter) {
      const l = firstLine + added;
      v.cursor = l > after.lastLine() ? pos(after.lastLine(), 0) : pos(l, 0);
    } else {
      v.cursor = pos(firstLine, firstNonBlankFix(after, firstLine));
    }
    v.curswant = v.cursor.col;
    return;
  }
  const width = kind.width;
  const rows = r.text.split("\n").map((s) => Array.from(s));
  const len = doc.len(cur.line);
  const col = before || len === 0 ? cur.col : cur.col + 1;
  const edits: Edit[] = [];
  let appendLines = "";
  rows.forEach((row, i) => {
    let piece = "";
    for (let k = 0; k < count; k++) {
      piece += row.join("");
      const pad = Math.max(0, width - row.length);
      if (k + 1 < count) {
        piece += " ".repeat(pad);
      }
    }
    const l = cur.line + i;
    if (l > doc.lastLine()) {
      appendLines += `\n${" ".repeat(col)}${piece}`;
      return;
    }
    const llen = doc.len(l);
    let text = "";
    if (llen < col) {
      text += " ".repeat(col - llen);
    }
    if (col < llen) {
      const pad = width * count - Math.min(charLen(piece), width * count);
      piece += " ".repeat(pad);
    }
    text += piece;
    edits.push(edit(doc.lineStart(l) + Math.min(col, llen), 0, text));
  });
  edits.reverse();
  if (appendLines !== "") {
    edits.unshift(edit(buf.rope().lenChars(), 0, appendLines));
  }
  v.apply(buf, edits);
  v.cursor = pos(cur.line, col);
  v.clampCursor(new Doc(buf.rope()));
  v.curswant = v.cursor.col;
}

export function visualPut(v: Vim, buf: Buffer, reg: string | null, count: number, keepUnnamed: boolean): void {
  const saved = v.regs.get(reg);
  const doc = new Doc(buf.rope());
  const mode = v.state.t === "visual" ? v.state.mode : "char";
  const region = visualRegion(v, doc, false);
  v.leaveVisual(buf);
  deleteRegion(v, buf, keepUnnamed ? "_" : null, region, false, false);
  if (saved === null) {
    v.message("E353: Nothing in register");
    v.fail();
    return;
  }
  const after = new Doc(buf.rope());
  const emptied = buf.rope().lenChars() === 0;
  if (mode === "line") {
    const forward = v.cursor.line < region.start.line;
    const lines = saved.kind.t === "line" ? saved : register(`${saved.text}\n`, LINEWISE);
    putReg(v, buf, lines, count, !forward, false, false);
    if (emptied) {
      const d = new Doc(buf.rope());
      const last = d.lastLine();
      if (last > 0 && d.isEmptyLine(last)) {
        const at = d.lineStart(last) - 1;
        const cursor = cp(v.cursor);
        v.apply(buf, [edit(at, 1, "")]);
        v.cursor = cursor;
      }
    }
    return;
  }
  if (saved.kind.t === "line") {
    const forward = v.cursor.col < region.start.col;
    let at = after.offset(v.cursor);
    if (forward && v.cursor.col < after.len(v.cursor.line)) {
      at += 1;
    }
    v.apply(buf, [edit(at, 0, "\n")]);
    putReg(v, buf, saved, count, false, false, false);
    return;
  }
  const forward = v.cursor.col < region.start.col;
  putReg(v, buf, saved, count, !forward, false, false);
}

export function tilde(v: Vim, buf: Buffer, count: number): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  const len = doc.len(cur.line);
  if (len === 0) {
    v.cancelDot();
    v.fail();
    return;
  }
  const end = Math.min(cur.col + count, len);
  caseRegion(v, buf, { start: cur, end: pos(cur.line, end - 1), shape: { t: "char", inclusive: true }, visual: false }, "tilde");
  const after = new Doc(buf.rope());
  v.cursor = pos(cur.line, Math.min(end, after.maxCol(cur.line)));
  v.curswant = v.cursor.col;
}

export function replaceChars(v: Vim, buf: Buffer, c: string, count: number): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  const len = doc.len(cur.line);
  if (cur.col + count > len) {
    v.cancelDot();
    v.fail();
    return;
  }
  const at = doc.offset(cur);
  if (c === "\n") {
    const cs = doc.lineChars(cur.line);
    const indent = v.options.autoindent ? cs.slice(0, leadingBlanks(cs)).join("") : "";
    const rest = cs.slice(cur.col + count);
    const skip = v.options.autoindent ? leadingBlanks(rest) : 0;
    v.apply(buf, [edit(at, count + skip, `\n${indent}`)]);
    v.cursor = pos(cur.line + 1, Math.max(0, charLen(indent) - 1));
    v.clampCursor(new Doc(buf.rope()));
    v.curswant = v.cursor.col;
    return;
  }
  v.apply(buf, [edit(at, count, c.repeat(count))]);
  v.cursor = pos(cur.line, cur.col + count - 1);
  v.curswant = v.cursor.col;
}

export function increment(v: Vim, buf: Buffer, delta: number): void {
  const doc = new Doc(buf.rope());
  const line = v.cursor.line;
  const found = findNumber(doc.lineChars(line), v.cursor.col);
  if (found === null) {
    v.cancelDot();
    v.fail();
    return;
  }
  const [from, to, text] = found;
  const at = doc.lineStart(line) + from;
  const next = addToNumber(text, delta);
  const n = charLen(next);
  v.cursor = pos(line, v.cursor.col);
  v.apply(buf, [edit(at, to - from, next)]);
  v.cursor = pos(line, from + n - 1);
  v.curswant = v.cursor.col;
}

export function visualIncrement(v: Vim, buf: Buffer, delta: number): void {
  const doc = new Doc(buf.rope());
  const r = visualRegion(v, doc, true);
  v.leaveVisual(buf);
  const edits: Edit[] = [];
  for (let l = r.start.line; l <= r.end.line; l++) {
    const cs = doc.lineChars(l);
    let fromCol = 0;
    if (r.shape.t === "char" && l === r.start.line) {
      fromCol = r.start.col;
    } else if (r.shape.t === "block") {
      fromCol = r.shape.left;
    }
    const found = findNumber(cs, fromCol);
    if (found !== null) {
      edits.push(edit(doc.lineStart(l) + found[0], found[1] - found[0], addToNumber(found[2], delta)));
    }
  }
  edits.reverse();
  v.cursor = pos(r.start.line, r.shape.t === "line" ? 0 : r.start.col);
  v.apply(buf, edits);
  v.clampCursor(new Doc(buf.rope()));
}

export function charSpan(doc: Doc, start: Pos, end: Pos, inclusive: boolean): [number, number] {
  const from = doc.offset(start);
  let to = doc.lineStart(end.line) + Math.min(end.col, doc.len(end.line));
  if (inclusive && end.col < doc.len(end.line)) {
    to += 1;
  }
  return [from, Math.max(to, from)];
}

export function firstNonBlankFix(doc: Doc, line: number): number {
  const first = doc.firstNonBlank(line);
  const len = doc.len(line);
  return first >= len && len > 0 ? len - 1 : first;
}

export function indentWidth(ws: string[], tabstop: number): number {
  const ts = Math.max(1, tabstop);
  let w = 0;
  for (const c of ws) {
    w = c === "\t" ? (Math.floor(w / ts) + 1) * ts : w + 1;
  }
  return w;
}

function isHex(c: string | undefined): boolean {
  return c !== undefined && /^[0-9A-Fa-f]$/.test(c);
}

function isDigit(c: string | undefined): boolean {
  return c !== undefined && /^[0-9]$/.test(c);
}

export function findNumber(cs: string[], col: number): [number, number, string] | null {
  if (cs.length === 0) {
    return null;
  }
  for (let start = Math.min(col, cs.length - 1); start >= 0; start--) {
    const nx = cs[start + 1];
    if (cs[start] === "0" && (nx === "x" || nx === "X" || nx === "b" || nx === "B")) {
      const hex = nx === "x" || nx === "X";
      const digit = (c: string | undefined): boolean => (hex ? isHex(c) : c === "0" || c === "1");
      let end = start + 2;
      while (end < cs.length && digit(cs[end])) {
        end += 1;
      }
      if (end > start + 2 && col < end) {
        return [start, end, cs.slice(start, end).join("")];
      }
      break;
    }
    const c = cs[start];
    if (!(isHex(c) || c === "x" || c === "X")) {
      break;
    }
  }
  let k = col;
  if (k < cs.length && isDigit(cs[k])) {
    while (k > 0 && isDigit(cs[k - 1])) {
      k -= 1;
    }
  } else {
    while (k < cs.length && !isDigit(cs[k])) {
      k += 1;
    }
    if (k >= cs.length) {
      return null;
    }
    if (cs[k] === "0" && (cs[k + 1] === "x" || cs[k + 1] === "X") && isHex(cs[k + 2])) {
      let end = k + 2;
      while (end < cs.length && isHex(cs[end])) {
        end += 1;
      }
      return [k, end, cs.slice(k, end).join("")];
    }
    if (cs[k] === "0" && (cs[k + 1] === "b" || cs[k + 1] === "B") && (cs[k + 2] === "0" || cs[k + 2] === "1")) {
      let end = k + 2;
      while (end < cs.length && (cs[end] === "0" || cs[end] === "1")) {
        end += 1;
      }
      return [k, end, cs.slice(k, end).join("")];
    }
  }
  let end = k;
  while (end < cs.length && isDigit(cs[end])) {
    end += 1;
  }
  const from = k > 0 && cs[k - 1] === "-" ? k - 1 : k;
  return [from, end, cs.slice(from, end).join("")];
}

const U64 = (1n << 64n) - 1n;
const I64_MAX = (1n << 63n) - 1n;
const I64_MIN = -(1n << 63n);

function parseRadix(digits: string, radix: number): bigint {
  let v = 0n;
  const big = BigInt(radix);
  for (const c of digits) {
    const d = parseInt(c, radix);
    if (Number.isNaN(d)) {
      return 0n;
    }
    v = v * big + BigInt(d);
    if (v > U64) {
      return 0n;
    }
  }
  return v;
}

export function addToNumber(text: string, delta: number): string {
  const lower = text.toLowerCase();
  const d = BigInt(delta);
  if (lower.startsWith("0x")) {
    const hex = lower.slice(2);
    const width = hex.length;
    const val = (parseRadix(hex, 16) + d) & U64;
    const letters = Array.from(text.slice(2)).filter((c) => /^[A-Za-z]$/.test(c));
    const lastLetter = letters[letters.length - 1];
    const upper = lastLetter !== undefined && /^[A-Z]$/.test(lastLetter);
    const raw = val.toString(16);
    const digits = (upper ? raw.toUpperCase() : raw).padStart(width, "0");
    return text.slice(0, 2) + digits;
  }
  if (lower.startsWith("0b")) {
    const bin = lower.slice(2);
    const width = bin.length;
    const val = (parseRadix(bin, 2) + d) & U64;
    return text.slice(0, 2) + val.toString(2).padStart(width, "0");
  }
  const negative = text.startsWith("-");
  const digits = text.replace(/^-+/, "");
  const width = digits.length;
  let parsed = 0n;
  if (/^[0-9]+$/.test(digits)) {
    parsed = BigInt(digits);
    if (parsed > I64_MAX) {
      parsed = 0n;
    }
  }
  const val = negative ? -parsed : parsed;
  let next = val + d;
  if (next > I64_MAX) {
    next = I64_MAX;
  }
  if (next < I64_MIN) {
    next = I64_MIN;
  }
  const padded = digits.startsWith("0") && width > 1;
  if (padded) {
    const s = (next < 0n ? -next : next).toString().padStart(width, "0");
    return next < 0n ? `-${s}` : s;
  }
  return next.toString();
}
