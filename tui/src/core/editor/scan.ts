import { separatorRow } from "../tables";
import { isJsSpace, jsTrimStart } from "../text";

export type LineKind =
  | { t: "blank" }
  | { t: "paragraph" }
  | { t: "heading"; level: number }
  | { t: "listItem"; indent: number; ordered: boolean }
  | { t: "task"; indent: number; checked: boolean }
  | { t: "quote" }
  | { t: "fenceOpen" }
  | { t: "fenceBody" }
  | { t: "fenceClose" }
  | { t: "tableRow" }
  | { t: "rule" }
  | { t: "embed" };

export function kindEq(a: LineKind, b: LineKind): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

export type Fence = { marker: string; len: number };

export const NO_FENCE: Fence = { marker: "", len: 0 };

export function fenceOpen(f: Fence): boolean {
  return f.marker !== "";
}

const MAX_LISTS = 12;

export type ListStack = { cols: number[] };

export function emptyStack(): ListStack {
  return { cols: [] };
}

export function stackDepth(s: ListStack): number {
  return s.cols.length;
}

export function stackCol(s: ListStack, level: number): number | null {
  return level < s.cols.length ? (s.cols[level] ?? 0) : null;
}

function innermost(s: ListStack): number {
  return s.cols.length === 0 ? 0 : (s.cols[s.cols.length - 1] ?? 0);
}

function closeTo(s: ListStack, indent: number): ListStack {
  const cols = [...s.cols];
  while (cols.length > 0 && indent < (cols[cols.length - 1] ?? 0)) {
    cols.pop();
  }
  return { cols };
}

function openList(s: ListStack, contentCol: number): ListStack {
  const col = Math.min(contentCol, 255);
  const cols = [...s.cols];
  if (cols.length === MAX_LISTS) {
    cols[MAX_LISTS - 1] = col;
  } else {
    cols.push(col);
  }
  return { cols };
}

export type Carry = { fence: Fence; lists: ListStack; quoted: ListStack; comment: boolean; blank: boolean };

export function emptyCarry(): Carry {
  return { fence: NO_FENCE, lists: emptyStack(), quoted: emptyStack(), comment: false, blank: false };
}

export type LineRecord = { kind: LineKind; carry: Carry; depth: number; words: number; table: number };

export function emptyRecord(): LineRecord {
  return { kind: { t: "blank" }, carry: emptyCarry(), depth: 0, words: 0, table: 0 };
}

export const HAS_PIPE = 1;
export const IS_SEPARATOR = 2;

function tableFlags(text: string): number {
  let flags = 0;
  if (text.includes("|")) {
    flags |= HAS_PIPE;
  }
  if (/^[-:| \t]*$/.test(text) && text.includes("---") && separatorRow(text) !== null) {
    flags |= IS_SEPARATOR;
  }
  return flags;
}

function countWords(text: string): number {
  let n = 0;
  let inWord = false;
  for (const c of text) {
    if (isJsSpace(c)) {
      inWord = false;
    } else if (!inWord) {
      inWord = true;
      n++;
    }
  }
  return n;
}

export function splitIndent(text: string): [number, string] {
  let cols = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === " ") {
      cols += 1;
    } else if (c === "\t") {
      cols += 4 - (cols % 4);
    } else {
      return [cols, text.slice(i)];
    }
  }
  return [cols, ""];
}

function fenceRun(rest: string): [string, number] | null {
  const marker = rest[0];
  if (marker !== "`" && marker !== "~") {
    return null;
  }
  let len = 0;
  while (rest[len] === marker) {
    len++;
  }
  return len >= 3 ? [marker, len] : null;
}

function isRule(rest: string): boolean {
  let marker: string | null = null;
  let count = 0;
  for (const c of rest) {
    if (c === " " || c === "\t") {
      continue;
    }
    if ((c === "-" || c === "*" || c === "_") && (marker === null || marker === c)) {
      marker = c;
      count += 1;
    } else {
      return false;
    }
  }
  return count >= 3;
}

export function afterListMarker(rest: string): [boolean, string] | null {
  const first = rest[0];
  if (first === undefined) {
    return null;
  }
  let ordered: boolean;
  let markerLen: number;
  if (first === "-" || first === "+" || first === "*") {
    ordered = false;
    markerLen = 1;
  } else if (/[0-9]/.test(first)) {
    let digits = 0;
    while (/[0-9]/.test(rest[digits] ?? "")) {
      digits++;
    }
    const after = rest[digits];
    if (digits > 9 || (after !== "." && after !== ")")) {
      return null;
    }
    ordered = true;
    markerLen = digits + 1;
  } else {
    return null;
  }
  const next = rest[markerLen];
  if (next === undefined) {
    return [ordered, ""];
  }
  if (next === " " || next === "\t") {
    return [ordered, rest.slice(markerLen + 1)];
  }
  return null;
}

function isEmbed(restIn: string): boolean {
  const rest = restIn.replace(/\s+$/u, "");
  if (rest.startsWith("![[") && rest.endsWith("]]") && rest.length >= 5) {
    const inner = rest.slice(3, -2);
    return inner !== "" && !inner.includes("]]");
  }
  if (rest.startsWith("![") && rest.endsWith(")") && rest.length >= 3) {
    const inner = rest.slice(2, -1);
    return inner.split("](").length - 1 === 1;
  }
  return false;
}

export function quotePrefix(rest: string): number {
  let at = 0;
  let end = 0;
  while (rest[at] === ">") {
    at += 1;
    if (rest[at] === " ") {
      at += 1;
    }
    end = at;
    let gap = 0;
    while (gap < 3 && rest[at + gap] === " ") {
      gap++;
    }
    if (rest[at + gap] === ">") {
      at += gap;
    }
  }
  return end;
}

function contentCol(indent: number, rest: string): number {
  let marker = 0;
  while (marker < rest.length && rest[marker] !== " " && rest[marker] !== "\t") {
    marker++;
  }
  let spaces = 0;
  while (rest[marker + spaces] === " ") {
    spaces++;
  }
  const blank = rest.slice(marker).trim() === "";
  return indent + marker + (blank || spaces < 1 || spaces > 4 ? 1 : spaces);
}

export function scanLine(text: string, before: Carry): LineRecord {
  const record = scanBlock(text, before);
  const k = record.kind.t;
  if (k !== "fenceOpen" && k !== "fenceBody" && k !== "fenceClose") {
    record.table = tableFlags(text);
  }
  return record;
}

function countOf(text: string, needle: string): number {
  let n = 0;
  let at = text.indexOf(needle);
  while (at >= 0) {
    n++;
    at = text.indexOf(needle, at + needle.length);
  }
  return n;
}

function scanBlock(text: string, before: Carry): LineRecord {
  const words = countWords(text);
  const [indent, rest] = splitIndent(text);
  const record = (kind: LineKind, carry: Carry): LineRecord => ({ kind, carry, depth: 0, words, table: 0 });
  if (fenceOpen(before.fence)) {
    const run = indent <= 3 ? fenceRun(rest) : null;
    const closes = run !== null && run[0] === before.fence.marker && run[1] >= before.fence.len && rest.slice(run[1]).trim() === "";
    const carry: Carry = { ...before, blank: false, quoted: emptyStack() };
    return closes ? record({ t: "fenceClose" }, { ...carry, fence: NO_FENCE }) : record({ t: "fenceBody" }, carry);
  }
  if (rest === "") {
    return record({ t: "blank" }, { ...before, blank: true, quoted: emptyStack() });
  }
  const comment = before.comment !== (countOf(text, "%%") % 2 === 1);
  let lists = before.lists;
  const carry = (l: ListStack): Carry => ({ fence: NO_FENCE, lists: l, quoted: emptyStack(), comment, blank: false });
  if (indent <= 3) {
    const run = fenceRun(rest);
    if (run !== null && (run[0] !== "`" || !rest.slice(run[1]).includes("`"))) {
      lists = closeTo(lists, indent);
      const fence: Fence = { marker: run[0], len: Math.min(run[1], 255) };
      return record({ t: "fenceOpen" }, { ...carry(lists), fence, comment: before.comment });
    }
  }
  if (indent <= 3) {
    let hashes = 0;
    while (rest[hashes] === "#") {
      hashes++;
    }
    let kind: LineKind | null = null;
    const after = rest[hashes];
    if (hashes >= 1 && hashes <= 6 && (after === undefined || after === " " || after === "\t")) {
      kind = { t: "heading", level: hashes };
    } else if (isRule(rest)) {
      kind = { t: "rule" };
    } else if (rest.startsWith(">")) {
      lists = closeTo(lists, indent);
      const content = rest.slice(quotePrefix(rest));
      const [innerIndent, inner] = splitIndent(content);
      let quoted = before.quoted;
      let depth = 0;
      const nearest = closeTo(quoted, innerIndent);
      if (innerIndent < innermost(nearest) + 4 && afterListMarker(inner) !== null) {
        quoted = openList(nearest, contentCol(innerIndent, inner));
        depth = stackDepth(quoted);
      }
      return { kind: { t: "quote" }, carry: { ...carry(lists), quoted }, depth, words, table: 0 };
    }
    if (kind !== null) {
      lists = closeTo(lists, indent);
      return record(kind, carry(lists));
    }
  }
  const enclosing = closeTo(before.lists, indent);
  const marker = indent < innermost(enclosing) + 4 ? afterListMarker(rest) : null;
  if (marker !== null) {
    const [ordered, body] = marker;
    lists = openList(closeTo(lists, indent), contentCol(indent, rest));
    const depth = stackDepth(lists);
    const ind = Math.min(indent, 255);
    const b3 = body[3];
    const boxed =
      body.length >= 3 &&
      body[0] === "[" &&
      body[2] === "]" &&
      (body[1] === " " || body[1] === "x" || body[1] === "X") &&
      (b3 === undefined || b3 === " " || b3 === "\t");
    const kind: LineKind = boxed ? { t: "task", indent: ind, checked: body[1] !== " " } : { t: "listItem", indent: ind, ordered };
    return { kind, carry: carry(lists), depth, words, table: 0 };
  }
  if (before.blank) {
    lists = closeTo(lists, indent);
  }
  const kind: LineKind = isEmbed(rest) ? { t: "embed" } : rest.startsWith("|") ? { t: "tableRow" } : { t: "paragraph" };
  return record(kind, carry(lists));
}

export function isListLine(text: string): boolean {
  return afterListMarker(jsTrimStart(text)) !== null;
}
