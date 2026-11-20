import { formatAppLink, matchAppLink } from "../app-links";
import { embeddedContent, parseNote, type NoteIndex } from "../knowledge";
import { charLen } from "../rope";
import { isJsSpace, jsTrim, jsTrimStart, strWidth } from "../text";
import { caret, selEmpty, selFrom, selTo, type EditorCore } from "./core";
import type { Selection } from "./history";
import { F, faceHas, spansAndLinks, plainFace, type Face, type Link } from "./inline";
import { Layout, type LinkDecor, type RowSpec, type Seg } from "./layout";
import { LinkContext, type Completions, type Follow } from "./links";
import { EditorTable } from "./table";
import type { Format, PastedLink } from "./types";

type Shape = { t: "wrap"; before: string; after: string } | { t: "prefix"; prefix: string };

function shapeOf(f: Format): Shape {
  switch (f) {
    case "bold":
      return { t: "wrap", before: "**", after: "**" };
    case "italic":
      return { t: "wrap", before: "*", after: "*" };
    case "strike":
      return { t: "wrap", before: "~~", after: "~~" };
    case "highlight":
      return { t: "wrap", before: "==", after: "==" };
    case "code":
      return { t: "wrap", before: "`", after: "`" };
    case "link":
      return { t: "wrap", before: "[", after: "](https://)" };
    case "wiki":
      return { t: "wrap", before: "[[", after: "]]" };
    case "comment":
      return { t: "wrap", before: "%%", after: "%%" };
    case "heading":
      return { t: "prefix", prefix: "## " };
    case "quote":
      return { t: "prefix", prefix: "> " };
    case "bullet":
      return { t: "prefix", prefix: "- " };
    case "ordered":
      return { t: "prefix", prefix: "1. " };
    case "callout":
      return { t: "wrap", before: "> [!info] Note\n> ", after: "" };
    case "fence":
      return { t: "wrap", before: "```\n", after: "\n```" };
  }
}

export class Changes {
  items: Array<[number, number, string]> = [];

  push(from: number, to: number, insert: string): void {
    this.items.push([from, to, insert]);
  }

  isEmpty(): boolean {
    return this.items.length === 0;
  }

  map(pos: number, assoc: number): number {
    let delta = 0;
    for (const [from, to, insert] of this.items) {
      if (pos < from) {
        break;
      }
      const inserted = charLen(insert);
      const removed = to - from;
      if (to > pos || (to === pos && assoc < 0 && removed === 0)) {
        const start = from + delta;
        return pos === from || assoc < 0 ? start : start + inserted;
      }
      delta += inserted - removed;
    }
    return pos + delta;
  }

  mapSelection(sel: Selection, assoc: number): Selection {
    if (selEmpty(sel)) {
      return caret(this.map(sel.head, assoc));
    }
    const from = this.map(selFrom(sel), 1);
    const to = this.map(selTo(sel), -1);
    return sel.anchor <= sel.head ? { anchor: from, head: to } : { anchor: to, head: from };
  }
}

type CtxKind = "quote" | "bullet" | "ordered";

type Ctx = { kind: CtxKind; from: number; to: number; spaceBefore: string; spaceAfter: string; mark: string; item: number | null; num: number };

function ctxBlank(c: Ctx, maxWidth: number | null, trailing: boolean): string {
  let result = c.spaceBefore + (c.kind === "quote" ? ">" : "");
  if (maxWidth !== null) {
    while (charLen(result) < maxWidth) {
      result += " ";
    }
    return result;
  }
  const width = Math.max(0, c.to - c.from - c.spaceAfter.length);
  while (charLen(result) < width) {
    result += " ";
  }
  if (trailing) {
    result += c.spaceAfter;
  }
  return result;
}

function ctxMarker(c: Ctx, add: number): string {
  const n = c.kind === "ordered" ? String(c.num + add) : "";
  return `${c.spaceBefore}${n}${c.mark}${c.spaceAfter}`;
}

function column(cs: string[], to: number): number {
  let col = 0;
  for (const c of cs.slice(0, Math.min(to, cs.length))) {
    col = c === "\t" ? col + 4 - (col % 4) : col + 1;
  }
  return col;
}

function isWs(c: string | undefined): boolean {
  return c !== undefined && /^\s$/u.test(c);
}

function listCtx(cs: string[], fromIn: number, at: number, item: number | null): Ctx | null {
  const from = Math.min(fromIn, at);
  const spaceBefore = " ".repeat(at - from);
  const spaces = (f: number): number => {
    let n = 0;
    while (cs[Math.min(f, cs.length) + n] === " ") {
      n++;
    }
    return n;
  };
  const c = cs[at];
  if (c === undefined) {
    return null;
  }
  if (c === "-" || c === "+" || c === "*") {
    let end = at + 1;
    let mark = c;
    const gap = spaces(end);
    if (gap >= 1 && gap <= 4 && cs[end + gap] === "[" && " xX".includes(cs[end + gap + 1] ?? "?") && cs[end + gap + 2] === "]" && spaces(end + gap + 3) > 0) {
      mark += " ".repeat(gap) + "[ ]";
      end += gap + 3;
    }
    let after = spaces(end);
    if (after === 0) {
      return null;
    }
    let len = end - at + after;
    if (after > 4) {
      after -= 4;
      len -= 4;
    }
    return { kind: "bullet", from, to: at + len, spaceBefore, spaceAfter: " ".repeat(after), mark, item, num: 0 };
  }
  if (/[0-9]/.test(c)) {
    let digits = 0;
    while (/[0-9]/.test(cs[at + digits] ?? "")) {
      digits++;
    }
    const delimiter = cs[at + digits];
    if (delimiter !== "." && delimiter !== ")") {
      return null;
    }
    let after = spaces(at + digits + 1);
    let len = digits + 1 + after;
    if (after >= 4) {
      after -= 4;
      len -= 4;
    }
    const num = Number(cs.slice(at, at + digits).join(""));
    if (!Number.isFinite(num)) {
      return null;
    }
    return { kind: "ordered", from, to: at + len, spaceBefore, spaceAfter: " ".repeat(after), mark: delimiter, item, num };
  }
  return null;
}

type TaskLine = { indent: number; bullet: number; task: string | null; rest: number };

function parseTaskLine(text: string): TaskLine {
  const cs = Array.from(text);
  const len = cs.length;
  const blank = (c: string | undefined): boolean => c === " " || c === "\t";
  let indent = 0;
  while (indent < len && isJsSpace(cs[indent] ?? "")) {
    indent++;
  }
  let at = indent;
  let marker = 0;
  const c = cs[at];
  if (c === "-" || c === "*" || c === "+") {
    marker = 1;
  } else if (c !== undefined && /[0-9]/.test(c)) {
    let digits = 0;
    while (/[0-9]/.test(cs[at + digits] ?? "")) {
      digits++;
    }
    const d = cs[at + digits];
    marker = d === "." || d === ")" ? digits + 1 : 0;
  }
  let gap = 0;
  while (blank(cs[Math.min(at + marker, len) + gap])) {
    gap++;
  }
  const bullet = marker > 0 && gap > 0 ? marker : 0;
  if (bullet > 0) {
    at += marker + gap;
  }
  const boxed = at + 2 < len && cs[at] === "[" && " xX".includes(cs[at + 1] ?? "?") && cs[at + 2] === "]";
  let task: string | null = null;
  if (boxed) {
    task = cs[at + 1] ?? null;
    at += 3;
    if (blank(cs[at])) {
      at += 1;
    }
  }
  return { indent, bullet, task: bullet > 0 ? task : null, rest: len - at };
}

export const MAX_ROWS = 20;
const INSET = 2;
const MAX_TRAIL = 4;
const ACCENT: Face = { bits: F.LINK | F.BADGE, heading: 0, color: null };

let factory: ((text: string) => EditorText) | null = null;

export function setEditorFactory(make: (text: string) => EditorText): void {
  factory = make;
}

function seg(x: number, text: string, face: Face, at: number): Seg {
  return { start: at, end: at, x, width: strWidth(text), text, face, unit: false, glyph: null };
}

function embedRow(segs: Seg[], at: number): RowSpec {
  const all: Seg[] = [seg(0, "│", ACCENT, at)];
  for (const s of segs) {
    all.push({ ...s, x: s.x + INSET, start: at, end: at });
  }
  return { segs: all, virt: true, rule: false, lead: 0 };
}

export function embedTargetOf(text: string): string | null {
  if (!text.includes("![")) {
    return null;
  }
  const r = parseNote(text).references.find(
    (ref) => ref.embed && !ref.target.startsWith("file:") && text.slice(0, ref.from).trim() === "" && text.slice(ref.to).trim() === "",
  );
  return r === undefined ? null : r.target;
}

function viewRows(ed: EditorCore, width: number, at: number): RowSpec[] {
  const view = ed.view();
  return view.rows.map((vr) => {
    const layout = vr.layout;
    const info = layout.row(vr.row);
    const segs: Seg[] = [];
    const fill = (t: string): Seg => seg(0, t.repeat(width), { bits: F.RULE, heading: 0, color: null }, at);
    if (info.rule) {
      segs.push(fill("─"));
    } else if (layout.table !== null) {
      segs.push(seg(0, layout.rowText(vr.row), { bits: F.RULE, heading: 0, color: null }, at));
    } else if (!info.virt && layout.fill === "rule") {
      segs.push(fill("─"));
    } else if (info.lead > 0 && !info.virt) {
      segs.push(seg(0, layout.leadText, { bits: F.LIST_MARK, heading: 0, color: null }, at));
    }
    const grid = layout.table !== null && info.virt;
    if (!info.rule && !grid && (info.virt || layout.fill !== "rule")) {
      segs.push(...layout.rowSegs(vr.row).map((s) => ({ ...s })));
    }
    return embedRow(segs, at);
  });
}

export abstract class EditorText extends EditorTable {
  decor(link: Link): LinkDecor {
    if (this.links === null) {
      return { start: link.start, end: link.end, text: link.text, label: null, badge: null, missing: false };
    }
    return this.links.decor(link);
  }

  setIndex(index: NoteIndex, noteId: string): void {
    if (this.links !== null && this.links.index === index && this.links.noteId === noteId) {
      return;
    }
    this.links = new LinkContext(index, noteId);
    this.layouts.fill(null);
    this.cellWidths.fill(null);
    this.grids.entries = [];
  }

  linkContext(): LinkContext | null {
    return this.links;
  }

  lineLinks(line: number): Link[] {
    const r = this.record(line);
    if (r.kind.t === "fenceOpen" || r.kind.t === "fenceBody" || r.kind.t === "fenceClose") {
      return [];
    }
    const inComment = line > 0 && this.record(line - 1).carry.comment;
    return spansAndLinks(this.lineText(line), r.kind, r.depth, inComment)[1];
  }

  linkAt(at: number): Link | null {
    const line = this.doc.charToLine(Math.min(at, this.doc.lenChars()));
    const offset = at - this.lineStart(line);
    return this.lineLinks(line).find((l) => l.start <= offset && offset <= l.end) ?? null;
  }

  follow(link: Link): Follow {
    if (link.kind === "external") {
      return { t: "external", url: link.target };
    }
    return this.links === null ? { t: "nothing" } : this.links.follow(link.target);
  }

  followAtCaret(): Follow | null {
    const link = this.linkAt(this.sel.head);
    return link === null ? null : this.follow(link);
  }

  renderedLink(line: number, offset: number): Link | null {
    let rendered: boolean;
    if (this.gridOf(line) !== null) {
      const ec = this.editingCell();
      rendered = ec === null || ec[0].line !== line || !(offset >= ec[0].span.start && offset <= ec[0].span.limit);
    } else {
      rendered = this.formOf(line) === "rendered";
    }
    if (!rendered) {
      return null;
    }
    return this.lineLinks(line).find((l) => l.kind !== "embed" && l.start <= offset && offset < l.end) ?? null;
  }

  embedTarget(text: string): string | null {
    return embedTargetOf(text);
  }

  embedBlock(layout: Layout, target: string): Layout {
    const links = this.links;
    if (links === null) {
      return layout;
    }
    const width = Math.max(2, this.wrapWidth() - INSET);
    const trail = this.embedTrail.length === 0 ? [links.noteId] : [...this.embedTrail];
    const content = embedContent(links.index, links.noteId, target, trail, width, layout.len);
    const rows = content.rows;
    let out = layout;
    if (layout.form === "rendered") {
      const first = rows.shift();
      if (first === undefined) {
        return layout;
      }
      first.virt = false;
      first.segs = first.segs.map((s, n) => ({ ...s, start: 0, end: n === 0 ? 0 : layout.len, unit: n > 0 }));
      const block = Layout.assemble(layout.form, layout.len, "", [first]);
      block.embed = { note: content.note === null ? null : content.note[0], head: 0 };
      for (const r of rows) {
        block.pushSpec(r);
      }
      out = block;
    } else {
      const head = layout.rows.length;
      for (const r of rows) {
        layout.pushSpec(r);
      }
      layout.embed = { note: content.note === null ? null : content.note[0], head };
    }
    out.block = true;
    return out;
  }

  change(changes: Changes, after: Selection, now: number): void {
    this.pendingClosers = [];
    const sorted = [...changes.items].sort((a, b) => a[0] - b[0]);
    const sequential: Array<[number, number, string]> = sorted.reverse().map(([from, to, insert]) => [from, to - from, insert]);
    this.edit(sequential, after, "other", now);
  }

  private sliceText(from: number, to: number): string {
    return this.doc.slice(from, Math.min(to, this.doc.lenChars()));
  }

  format(f: Format, now: number): void {
    const s = shapeOf(f);
    if (s.t === "wrap") {
      this.wrapSelection(s.before, s.after, now);
    } else {
      this.prefixLines(s.prefix, now);
    }
  }

  private wrapSelection(before: string, after: string, now: number): void {
    const from = selFrom(this.sel);
    const to = selTo(this.sel);
    const bl = charLen(before);
    const al = charLen(after);
    const outside = from >= bl && this.sliceText(from - bl, from) === before && this.sliceText(to, to + al) === after;
    const changes = new Changes();
    if (outside) {
      changes.push(from - bl, from, "");
      if (al > 0) {
        changes.push(to, to + al, "");
      }
      this.change(changes, { anchor: from - bl, head: to - bl }, now);
      return;
    }
    const selected = this.sliceText(from, to);
    const text = selected === "" ? "text" : selected;
    changes.push(from, to, `${before}${text}${after}`);
    const anchor = from + bl;
    this.change(changes, { anchor, head: anchor + charLen(text) }, now);
  }

  selectedLines(): [number, number] {
    const from = selFrom(this.sel);
    const to = selTo(this.sel);
    const last = to > from ? to - 1 : to;
    return [this.doc.charToLine(from), this.doc.charToLine(Math.max(last, from))];
  }

  private prefixLines(prefix: string, now: number): void {
    const [first, last] = this.selectedLines();
    let remove = true;
    for (let l = first; l <= last; l++) {
      if (!this.lineText(l).startsWith(prefix)) {
        remove = false;
      }
    }
    const length = charLen(prefix);
    const changes = new Changes();
    for (let l = first; l <= last; l++) {
      const start = this.lineStart(l);
      if (remove) {
        changes.push(start, start + length, "");
      } else {
        changes.push(start, start, prefix);
      }
    }
    this.change(changes, changes.mapSelection(this.sel, -1), now);
  }

  toggleTask(now: number): void {
    const [first, last] = this.selectedLines();
    const lines: Array<[number, string, TaskLine]> = [];
    for (let l = first; l <= last; l++) {
      const text = this.lineText(l);
      lines.push([this.lineStart(l), text, parseTaskLine(text)]);
    }
    const allTasks = lines.every(([, , p]) => p.task !== null);
    const allChecked = allTasks && lines.every(([, , p]) => p.task === "x" || p.task === "X");
    const changes = new Changes();
    for (const [start, text, p] of lines) {
      const cs = Array.from(text);
      if (p.task !== null) {
        if (!allTasks) {
          continue;
        }
        let bracket = -1;
        for (let at = p.indent + p.bullet; at < cs.length; at++) {
          if (cs[at] === "[") {
            bracket = at;
            break;
          }
        }
        if (bracket < 0) {
          continue;
        }
        changes.push(start + bracket + 1, start + bracket + 2, allChecked ? " " : "x");
      } else if (p.bullet > 0) {
        const afterBullet = start + cs.length - p.rest;
        changes.push(afterBullet, afterBullet, "[ ] ");
      } else {
        changes.push(start + p.indent, start + p.indent, "- [ ] ");
      }
    }
    if (changes.isEmpty()) {
      return;
    }
    this.change(changes, changes.mapSelection(this.sel, 1), now);
  }

  flipCheckbox(checked: boolean, from: number, to: number, now: number): void {
    const changes = new Changes();
    changes.push(from, to, checked ? "[ ]" : "[x]");
    this.change(changes, changes.mapSelection(this.sel, -1), now);
  }

  exitCodeBlock(now: number): boolean {
    const line = this.doc.charToLine(this.sel.head);
    const k = this.record(line).kind.t;
    if (k !== "fenceOpen" && k !== "fenceBody" && k !== "fenceClose") {
      return false;
    }
    const isClosing = (text: string): boolean => text.startsWith("```") && /^[ \t]*$/.test(text.slice(3));
    let fence = -1;
    for (let at = line + 1; at < this.lines.length; at++) {
      if (isClosing(this.lineText(at))) {
        fence = at;
        break;
      }
    }
    if (fence < 0) {
      return false;
    }
    const len = this.doc.lenChars();
    if (fence + 1 < this.lines.length) {
      this.sel = caret(this.lineStart(fence + 1));
      this.stickEnd = false;
      this.afterMotion(false);
    } else {
      const changes = new Changes();
      changes.push(len, len, "\n");
      this.change(changes, caret(len + 1), now);
    }
    return true;
  }

  autoCloseFence(now: number): void {
    if (!selEmpty(this.sel)) {
      return;
    }
    const pos = this.sel.head;
    const line = this.doc.charToLine(pos);
    if (this.record(line).kind.t !== "fenceOpen") {
      return;
    }
    const cs = Array.from(this.lineText(line));
    const col = pos - this.lineStart(line);
    const before = cs.slice(0, col).join("");
    const after = cs.slice(col);
    if (jsTrimStart(before) !== "```" || !after.every((c) => isJsSpace(c))) {
      return;
    }
    if (line + 1 < this.lines.length && jsTrim(this.lineText(line + 1)) === "```") {
      return;
    }
    const changes = new Changes();
    changes.push(pos, pos, "\n```");
    this.change(changes, caret(pos), now);
  }

  private lineChars(line: number): string[] {
    return Array.from(this.lineText(line));
  }

  private static quotedMarker(cs: string[]): number | null {
    let at = 0;
    while (cs[at] === " ") {
      at++;
    }
    if (cs[at] !== ">") {
      return null;
    }
    while (cs[at] === ">") {
      at += 1 + (cs[at + 1] === " " ? 1 : 0);
      let gap = 0;
      while (gap < 3 && cs[Math.min(at, cs.length) + gap] === " ") {
        gap++;
      }
      if (cs[at + gap] === ">") {
        at += gap;
      }
    }
    while (cs[at] === " ") {
      at++;
    }
    return listCtx(cs, at, at, null) === null ? null : at;
  }

  private listItems(line: number): [Array<[number, number]>, number] {
    const cls = (cs: string[], at: number): string | null => {
      const ctx = listCtx(cs, at, at, null);
      return ctx === null ? null : (Array.from(ctx.mark)[0] ?? null);
    };
    const cs = this.lineChars(line);
    if (this.record(line).kind.t === "quote") {
      const col = EditorText.quotedMarker(cs);
      if (col === null) {
        return [[[line, 0]], 0];
      }
      const own = cls(cs, col);
      const sibling = (at: number): boolean => {
        const c2 = this.lineChars(at);
        return this.record(at).kind.t === "quote" && EditorText.quotedMarker(c2) === col && cls(c2, col) === own;
      };
      let first = line;
      while (first > 0 && sibling(first - 1)) {
        first--;
      }
      let last = line;
      while (last + 1 < this.lines.length && sibling(last + 1)) {
        last++;
      }
      const items: Array<[number, number]> = [];
      for (let at = first; at <= last; at++) {
        items.push([at, col]);
      }
      return [items, line - first];
    }
    const depth = this.record(line).depth;
    const marker = (at: number): [number, string | null] => {
      const c2 = this.lineChars(at);
      let col = 0;
      while (c2[col] === " " || c2[col] === "\t") {
        col++;
      }
      return [col, cls(c2, col)];
    };
    const [ownCol, own] = marker(line);
    const items: Array<[number, number]> = [[line, ownCol]];
    let at = line;
    while (at > 0) {
      at--;
      const r = this.record(at);
      if (r.carry.lists.cols.length < depth) {
        break;
      }
      if (r.depth === depth) {
        const [col, c] = marker(at);
        if (c !== own) {
          break;
        }
        items.push([at, col]);
      }
    }
    items.reverse();
    const index = items.length - 1;
    for (let l = line + 1; l < this.lines.length; l++) {
      const r = this.record(l);
      if (r.carry.lists.cols.length < depth) {
        break;
      }
      if (r.depth === depth) {
        const [col, c] = marker(l);
        if (c !== own) {
          break;
        }
        items.push([l, col]);
      }
    }
    return [items, index];
  }

  private contexts(line: number): Ctx[] {
    const cs = this.lineChars(line);
    let indent = 0;
    while (cs[indent] === " " || cs[indent] === "\t") {
      indent++;
    }
    const contexts: Ctx[] = [];
    const k = this.record(line).kind.t;
    if (k === "listItem" || k === "task") {
      const parents: number[] = [];
      let want = Math.max(0, this.record(line).depth - 1);
      let at = line;
      while (want > 0 && at > 0) {
        at--;
        const depth = this.record(at).depth;
        if (depth === want) {
          parents.push(at);
          want--;
        } else if (depth !== 0 && depth < want) {
          break;
        }
      }
      const lists = this.record(line).carry.lists;
      parents.reverse().forEach((parent, level) => {
        const text = this.lineChars(parent);
        let m = 0;
        while (text[m] === " " || text[m] === "\t") {
          m++;
        }
        const from = level > 0 ? (lists.cols[level - 1] ?? m) : m;
        const ctx = listCtx(text, from, m, parent);
        if (ctx !== null) {
          contexts.push(ctx);
        }
      });
      const from = contexts.length > 0 ? (lists.cols[contexts.length - 1] ?? indent) : indent;
      const ctx = listCtx(cs, from, indent, line);
      if (ctx !== null) {
        contexts.push(ctx);
      }
    } else if (k === "quote") {
      let at = indent;
      while (cs[at] === ">") {
        const space = cs[at + 1] === " " ? 1 : 0;
        contexts.push({ kind: "quote", from: at, to: at + 1 + space, spaceBefore: "", spaceAfter: " ".repeat(space), mark: ">", item: null, num: 0 });
        at += 1 + space;
        let gap = 0;
        while (gap < 3 && cs[Math.min(at, cs.length) + gap] === " ") {
          gap++;
        }
        if (cs[at + gap] === ">") {
          at += gap;
        }
      }
      let start = at;
      while (cs[start] === " ") {
        start++;
      }
      const ctx = listCtx(cs, start, start, line);
      if (ctx !== null) {
        contexts.push(ctx);
      }
    }
    return contexts;
  }

  private renumber(item: number, offset: number, changes: Changes): void {
    const [items, index] = this.listItems(item);
    let previous: number | null = null;
    for (const [line, col] of items.slice(index)) {
      const cs = this.lineChars(line);
      let digits = 0;
      while (/[0-9]/.test(cs[Math.min(col, cs.length) + digits] ?? "")) {
        digits++;
      }
      const text = cs.slice(Math.min(col, cs.length), col + digits).join("");
      if (!/^[0-9]+$/.test(text)) {
        return;
      }
      const num = Number(text);
      if (previous !== null) {
        if (num !== previous + 1) {
          return;
        }
        const start = this.lineStart(line) + col;
        changes.push(start, start + digits, String(previous + 2 + offset));
      }
      previous = num;
    }
  }

  private isLoose(item: number): boolean {
    const [items] = this.listItems(item);
    const second = items[1];
    if (second === undefined) {
      return false;
    }
    return second[0] > 0 && Array.from(this.lineText(second[0] - 1)).every((c) => isWs(c) || c === ">");
  }

  newlineContinueMarkup(now: number): boolean {
    if (!selEmpty(this.sel)) {
      return false;
    }
    const pos = this.sel.head;
    const line = this.doc.charToLine(pos);
    const lineFrom = this.lineStart(line);
    const col = pos - lineFrom;
    const cs = this.lineChars(line);
    const contexts = this.contexts(line);
    while (contexts.length > 0 && (contexts[contexts.length - 1]?.from ?? 0) > col) {
      contexts.pop();
    }
    const inner = contexts[contexts.length - 1];
    if (inner === undefined) {
      return false;
    }
    const markupEnd = inner.to - inner.spaceAfter.length;
    if (markupEnd > col) {
      return false;
    }
    const restBlank = cs.slice(Math.min(inner.to, cs.length)).every((c) => isWs(c));
    const emptyLine = col >= markupEnd && restBlank;
    const outer = contexts.length >= 2 ? (contexts[contexts.length - 2] ?? null) : null;
    const changes = new Changes();
    if (inner.item !== null && emptyLine && inner.kind !== "quote") {
      const item = inner.item;
      const [, index] = this.listItems(item);
      const afterBlank = line > 0 && Array.from(this.lineText(line - 1)).every((c) => isWs(c) || c === ">");
      if (index !== 1 || afterBlank) {
        let deleteTo: number;
        let insert: string;
        if (outer !== null && outer.item !== null) {
          deleteTo = lineFrom + outer.from;
          insert = ctxMarker(outer, 1);
        } else if (outer !== null) {
          deleteTo = lineFrom + outer.to;
          insert = "";
        } else {
          deleteTo = lineFrom;
          insert = "";
        }
        const c = deleteTo + charLen(insert);
        changes.push(deleteTo, pos, insert);
        if (inner.kind === "ordered") {
          this.renumber(item, -2, changes);
        }
        if (outer !== null && outer.kind === "ordered" && outer.item !== null) {
          this.renumber(outer.item, 0, changes);
        }
        this.change(changes, caret(c), now);
      } else {
        const insert = this.blankLine(contexts, cs);
        const c = pos + charLen(insert) + 1;
        changes.push(lineFrom, lineFrom, `${insert}\n`);
        this.change(changes, caret(c), now);
      }
      return true;
    }
    if (inner.kind === "quote" && emptyLine && line > 0) {
      const previous = this.lineChars(line - 1);
      let trimmed = 0;
      for (let i = previous.length - 1; i >= 0; i--) {
        if (!isWs(previous[i])) {
          trimmed = i + 1;
          break;
        }
      }
      if (trimmed > 0 && previous[trimmed - 1] === ">" && trimmed - 1 === inner.from) {
        const previousFrom = this.lineStart(line - 1);
        changes.push(previousFrom + inner.from, previousFrom + previous.length, "");
        changes.push(lineFrom + inner.from, lineFrom + cs.length, "");
        this.change(changes, changes.mapSelection(this.sel, -1), now);
        return true;
      }
    }
    if (inner.kind === "ordered" && inner.item !== null) {
      this.renumber(inner.item, 0, changes);
    }
    let insert = "";
    const last = contexts.length - 1;
    contexts.forEach((ctx, index) => {
      if (index === last) {
        insert += ctxMarker(ctx, 1);
      } else {
        const width = Math.max(0, column(cs, contexts[index + 1]?.from ?? 0) - charLen(insert));
        insert += ctxBlank(ctx, width, true);
      }
    });
    let from = col;
    while (from > 0 && isWs(cs[from - 1])) {
      from--;
    }
    if (inner.item !== null && this.isLoose(inner.item)) {
      insert = `${this.blankLine(contexts, cs)}\n${insert}`;
    }
    const c = lineFrom + from + charLen(insert) + 1;
    changes.push(lineFrom + from, pos, `\n${insert}`);
    this.change(changes, caret(c), now);
    return true;
  }

  private blankLine(contexts: Ctx[], cs: string[]): string {
    let insert = "";
    if (contexts.length < 2) {
      return insert;
    }
    const last = contexts.length - 2;
    for (let index = 0; index <= last; index++) {
      const ctx = contexts[index];
      if (ctx === undefined) {
        continue;
      }
      const width = index < last ? Math.max(0, column(cs, contexts[index + 1]?.from ?? 0) - charLen(insert)) : null;
      insert += ctxBlank(ctx, width, index < last);
    }
    return insert;
  }

  deleteMarkupBackward(now: number): boolean {
    if (!selEmpty(this.sel)) {
      return false;
    }
    const pos = this.sel.head;
    const line = this.doc.charToLine(pos);
    const lineFrom = this.lineStart(line);
    const col = pos - lineFrom;
    const cs = this.lineChars(line);
    const contexts = this.contexts(line);
    if (contexts.length === 0 && col > 0 && cs.slice(0, col).every((c) => c === " ") && line > 0) {
      const open = this.record(line - 1).carry.lists.cols.length;
      let item = -1;
      if (open > 0) {
        for (let at = line - 1; at >= 0; at--) {
          if (this.record(at).depth === open) {
            item = at;
            break;
          }
        }
      }
      if (item >= 0) {
        const text = this.lineChars(item);
        let start = 0;
        while (text[start] === " " || text[start] === "\t") {
          start++;
        }
        const from = open >= 2 ? (this.record(item).carry.lists.cols[open - 2] ?? start) : start;
        const ctx = listCtx(text, from, start, item);
        if (ctx !== null) {
          contexts.push(ctx);
        }
      }
    }
    const inner = contexts[contexts.length - 1];
    if (inner === undefined) {
      return false;
    }
    const spaceEnd = inner.to - inner.spaceAfter.length + (inner.spaceAfter === "" ? 0 : 1);
    const changes = new Changes();
    if (col > spaceEnd && cs.slice(Math.min(spaceEnd, col), col).every((c) => isWs(c))) {
      changes.push(lineFrom + spaceEnd, pos, "");
      this.change(changes, caret(lineFrom + spaceEnd), now);
      return true;
    }
    const onOwnLine = inner.item === null || inner.item >= line;
    const onlyBlanks = cs.slice(0, Math.min(inner.to, cs.length)).every((c) => isWs(c));
    if (col === spaceEnd && (onOwnLine || onlyBlanks)) {
      const start = lineFrom + inner.from;
      const hasMarkup = cs.slice(Math.min(inner.from, cs.length), Math.min(inner.to, cs.length)).some((c) => !isWs(c));
      const laterItem = inner.item !== null && inner.item === line && this.listItems(inner.item)[1] > 0;
      if (laterItem && hasMarkup) {
        const width = column(cs, inner.to) - column(cs, inner.from);
        const insert = ctxBlank(inner, width, true);
        const c = start + charLen(insert);
        changes.push(start, lineFrom + inner.to, insert);
        this.change(changes, caret(c), now);
        return true;
      }
      if (start < pos) {
        changes.push(start, pos, "");
        this.change(changes, caret(start), now);
        return true;
      }
    }
    return false;
  }

  private pasteStaysRaw(at: number): boolean {
    const line = this.doc.charToLine(at);
    const r = this.record(line);
    if (r.kind.t === "fenceOpen" || r.kind.t === "fenceBody" || r.kind.t === "fenceClose") {
      return true;
    }
    const before = at - this.lineStart(line);
    if (before === 0) {
      return false;
    }
    const text = this.lineText(line);
    const cs = Array.from(text);
    if (before >= 2 && cs[before - 2] === "]" && cs[before - 1] === "(") {
      return true;
    }
    const left = before - 1;
    const inComment = line > 0 && this.record(line - 1).carry.comment;
    const [spans, links] = spansAndLinks(text, r.kind, r.depth, inComment);
    return (
      spans.some((s) => s.start <= left && left < s.end && faceHas(s.face, F.CODE)) ||
      links.some((l) => l.start <= left && left < l.end && (l.kind === "external" || l.kind === "internal"))
    );
  }

  pasteAppLink(text: string, now: number): PastedLink | null {
    const found = matchAppLink(text);
    if (found === null || this.pasteStaysRaw(selFrom(this.sel))) {
      return null;
    }
    const link = formatAppLink(found, null);
    this.replaceSelection(link, "other", now);
    const linear = found.linear === null ? null : { workspace: found.linear.workspace, identifier: found.linear.identifier, url: found.url };
    return { link, linear };
  }

  replaceLink(old: string, next: string, now: number): boolean {
    if (old === next || old === "") {
      return false;
    }
    const text = this.text();
    const unit = text.indexOf(old);
    if (unit < 0) {
      return false;
    }
    const at = charLen(text.slice(0, unit));
    const was = charLen(old);
    const is = charLen(next);
    const map = (p: number): number => (p <= at ? p : p < at + was ? at : p + is - was);
    const after = { anchor: map(this.sel.anchor), head: map(this.sel.head) };
    this.pendingClosers = [];
    this.edit([[at, was, next]], after, "other", now);
    this.history.seal();
    this.ensureCaretVisible();
    return true;
  }

  private completionQuery(): [number, string] | null {
    if (!selEmpty(this.sel) || this.editorMode === "reading") {
      return null;
    }
    const head = this.sel.head;
    const line = this.doc.charToLine(head);
    const r = this.record(line);
    if (r.kind.t === "fenceOpen" || r.kind.t === "fenceBody" || r.kind.t === "fenceClose") {
      return null;
    }
    const start = this.lineStart(line);
    const before = Array.from(this.doc.slice(start, head));
    let typed = 0;
    while (typed < before.length && !"[]|".includes(before[before.length - 1 - typed] ?? "")) {
      typed++;
    }
    const open = before.length - typed - 2;
    if (open < 0 || before[open] !== "[" || before[open + 1] !== "[") {
      return null;
    }
    let slashes = 0;
    while (open - 1 - slashes >= 0 && before[open - 1 - slashes] === "\\") {
      slashes++;
    }
    if (slashes % 2 === 1) {
      return null;
    }
    const inComment = line > 0 && this.record(line - 1).carry.comment;
    const [spans] = spansAndLinks(this.lineText(line), r.kind, r.depth, inComment);
    const at = open + 1;
    if (spans.some((s) => s.start <= at && at < s.end && faceHas(s.face, F.CODE | F.COMMENT))) {
      return null;
    }
    return [start + open, before.slice(open + 2).join("")];
  }

  completions(): Completions | null {
    const q = this.completionQuery();
    if (q === null || this.links === null) {
      return null;
    }
    return { from: q[0], query: q[1], options: this.links.completions(q[1]) };
  }

  complete(from: number, target: string, now: number): void {
    const head = this.sel.head;
    if (from > head) {
      return;
    }
    let closers = 0;
    while (closers < 2 && this.charAt(head + closers) === "]") {
      closers++;
    }
    const link = `[[${target}]]`;
    this.edit([[from, head + closers - from, link]], caret(from + charLen(link)), "other", now);
    this.pendingClosers = [];
    this.history.seal();
    this.ensureCaretVisible();
  }
}

type Content = { note: [string, string] | null; rows: RowSpec[] };

function embedContent(index: NoteIndex, source: string, target: string, trail: string[], width: number, at: number): Content {
  const found = embeddedContent(index, source, target);
  const note = found.note;
  if (note === null) {
    return { note: null, rows: [embedRow([seg(0, found.content, plainFace(), at)], at)] };
  }
  if (trail.includes(note.id) || trail.length >= MAX_TRAIL) {
    return { note: null, rows: [embedRow([seg(0, `circular note embed: ${note.title}`, plainFace(), at)], at)] };
  }
  const rows: RowSpec[] = [embedRow([seg(0, note.title, ACCENT, at)], at)];
  if (factory === null) {
    return { note: [note.id, note.title], rows };
  }
  const inner = factory(found.content);
  inner.embedTrail = [...trail, note.id];
  inner.setIndex(index, note.id);
  inner.setMode("reading");
  inner.setViewport(width, MAX_ROWS);
  rows.push(...viewRows(inner, width, at));
  return { note: [note.id, note.title], rows };
}
