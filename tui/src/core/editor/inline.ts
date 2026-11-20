import { PDF_MARK, embedKind, embedsIn, parseEmbedAlt, type Kind } from "../attachments";
import { glyph, type Icon } from "../icons";
import { inlineEvents, type LinkType } from "../markdown";
import { decodeUriComponent } from "../text";
import { quotePrefix, type LineKind } from "./scan";

export type Rgb = readonly [number, number, number];

export type Face = { bits: number; heading: number; color: Rgb | null };

export const F = {
  BOLD: 1 << 0,
  ITALIC: 1 << 1,
  STRIKE: 1 << 2,
  CODE: 1 << 3,
  HIGHLIGHT: 1 << 4,
  LINK: 1 << 5,
  MARK: 1 << 6,
  QUOTE: 1 << 7,
  DONE: 1 << 8,
  COMMENT: 1 << 9,
  LIST_MARK: 1 << 10,
  RULE: 1 << 11,
  MATH: 1 << 12,
  CHECKBOX: 1 << 13,
  MISSING: 1 << 14,
  BADGE: 1 << 15,
  TAG: 1 << 16,
  FOOTNOTE: 1 << 17,
  CALLOUT: 1 << 18,
};

export function plainFace(): Face {
  return { bits: 0, heading: 0, color: null };
}

export function faceOf(bits: number): Face {
  return { bits, heading: 0, color: null };
}

export function faceHas(f: Face, bits: number): boolean {
  return (f.bits & bits) !== 0;
}

export function faceEq(a: Face, b: Face): boolean {
  return (
    a.bits === b.bits &&
    a.heading === b.heading &&
    (a.color === b.color || (a.color !== null && b.color !== null && a.color[0] === b.color[0] && a.color[1] === b.color[1] && a.color[2] === b.color[2]))
  );
}

export type Callout =
  | "note"
  | "info"
  | "tip"
  | "warning"
  | "danger"
  | "success"
  | "question"
  | "quote"
  | "example"
  | "bug"
  | "important"
  | "caution"
  | "abstract"
  | "other";

const CALLOUTS: readonly Callout[] = ["note", "info", "tip", "warning", "danger", "success", "question", "quote", "example", "bug", "important", "caution", "abstract"];

export function calloutOf(kind: string): Callout {
  const lower = kind.toLowerCase();
  return CALLOUTS.find((c) => c === lower) ?? "other";
}

export function calloutHeader(c: Callout): Rgb | null {
  switch (c) {
    case "info":
    case "abstract":
      return [0x44, 0x8a, 0xff];
    case "warning":
    case "important":
    case "caution":
      return [0xd0, 0xb0, 0x78];
    case "danger":
      return [0xd0, 0x88, 0x88];
    case "success":
      return [0x78, 0xb8, 0x88];
    case "tip":
      return [0x68, 0xb8, 0xa8];
    case "note":
      return [0x88, 0x98, 0xc8];
    case "question":
      return [0x98, 0x88, 0xc0];
    case "quote":
      return [0x88, 0x90, 0x98];
    case "example":
      return [0x68, 0xa8, 0xc8];
    case "bug":
      return [0xc8, 0x88, 0x88];
    case "other":
      return null;
  }
}

function calloutIcon(c: Callout): Icon {
  switch (c) {
    case "note":
    case "abstract":
      return "note";
    case "info":
    case "other":
      return "info";
    case "tip":
      return "tip";
    case "warning":
    case "important":
    case "caution":
      return "warning";
    case "danger":
      return "danger";
    case "success":
      return "success";
    case "question":
      return "question";
    case "quote":
      return "quote";
    case "example":
      return "example";
    case "bug":
      return "bug";
  }
}

function calloutTitle(c: Callout): string {
  return c === "other" ? "" : c.charAt(0).toUpperCase() + c.slice(1);
}

export type Glyph =
  | { t: "bullet"; hollow: boolean }
  | { t: "checkbox"; checked: boolean }
  | { t: "quoteBar" }
  | { t: "rule" }
  | { t: "embed"; kind: Kind }
  | { t: "callout"; kind: Callout; titled: boolean };

export function glyphEq(a: Glyph, b: Glyph): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

export function embedIcon(kind: Kind): Icon {
  return kind === "image" ? "picture" : kind === "pdf" ? "pdf" : "video";
}

export function glyphText(g: Glyph): string {
  switch (g.t) {
    case "bullet":
      return g.hollow ? "◦" : "•";
    case "checkbox":
      return g.checked ? "☑" : "☐";
    case "quoteBar":
      return "▎";
    case "rule":
      return "─";
    case "embed":
      return `${glyph(embedIcon(g.kind))} `;
    case "callout":
      return g.titled ? `${glyph(calloutIcon(g.kind))} ` : `${glyph(calloutIcon(g.kind))} ${calloutTitle(g.kind)}`;
  }
}

export type Role = { t: "text" } | { t: "mark" } | { t: "glyph"; glyph: Glyph };

export function roleEq(a: Role, b: Role): boolean {
  if (a.t === "glyph" && b.t === "glyph") {
    return glyphEq(a.glyph, b.glyph);
  }
  return a.t === b.t;
}

export type Span = { start: number; end: number; face: Face; role: Role };

export type LinkKind = "wiki" | "embed" | "internal" | "external";

export type Link = { start: number; end: number; text: [number, number]; kind: LinkKind; target: string; alias: boolean };

function blanksAt(text: string, from: number): number {
  let n = 0;
  while (text[from + n] === " " || text[from + n] === "\t") {
    n++;
  }
  return n;
}

function digitsAt(text: string, from: number): number {
  let n = 0;
  while (/[0-9]/.test(text[from + n] ?? "")) {
    n++;
  }
  return n;
}

export function listPrefixLen(text: string): number {
  let at = blanksAt(text, 0);
  const c = text[at];
  if (c === "-" || c === "+" || c === "*") {
    at += 1;
  } else if (c !== undefined && /[0-9]/.test(c)) {
    const d = digitsAt(text, at);
    const after = text[at + d];
    if (d > 9 || (after !== "." && after !== ")")) {
      return 0;
    }
    at += d + 1;
  } else {
    return 0;
  }
  const gap = blanksAt(text, at);
  if (gap === 0) {
    return 0;
  }
  at += gap;
  if (text.length >= at + 3 && text[at] === "[" && " xX".includes(text[at + 1] ?? "?") && text[at + 2] === "]") {
    const gap2 = blanksAt(text, at + 3);
    if (gap2 > 0) {
      at += 3 + gap2;
    }
  }
  return at < text.length ? at : 0;
}

export function quotePrefixLen(text: string): number {
  let indent = 0;
  while (indent < 3 && text[indent] === " ") {
    indent++;
  }
  const quote = quotePrefix(text.slice(indent));
  if (quote === 0) {
    return 0;
  }
  let end = indent + quote;
  end += listPrefixLen(text.slice(end));
  return end < text.length ? end : 0;
}

export function checkboxRange(text: string): [number, number] | null {
  let at = blanksAt(text, 0);
  if (text[at] === ">") {
    at += quotePrefix(text.slice(at));
    at += blanksAt(text, at);
  }
  const c = text[at];
  if (c === "-" || c === "+" || c === "*") {
    at += 1;
  } else if (c !== undefined && /[0-9]/.test(c)) {
    const d = digitsAt(text, at);
    const after = text[at + d];
    if (d > 9 || (after !== "." && after !== ")")) {
      return null;
    }
    at += d + 1;
  } else {
    return null;
  }
  const gap = blanksAt(text, at);
  at += gap;
  const b3 = text[at + 3];
  const boxed =
    gap > 0 &&
    text.length >= at + 3 &&
    text[at] === "[" &&
    " xX".includes(text[at + 1] ?? "?") &&
    text[at + 2] === "]" &&
    (b3 === undefined || b3 === " " || b3 === "\t");
  return boxed ? [at, at + 3] : null;
}

type Cell = { t: "text" } | { t: "mark" } | { t: "glyph"; glyph: Glyph } | { t: "more" };

class Canvas {
  faces: Face[];
  cells: Cell[];
  links: Link[] = [];

  constructor(len: number) {
    this.faces = Array.from({ length: len }, plainFace);
    this.cells = Array.from({ length: len }, (): Cell => ({ t: "text" }));
  }

  face(at: number): Face {
    return this.faces[at] ?? plainFace();
  }

  add(from: number, to: number, bits: number): void {
    for (let at = Math.min(from, to); at < to; at++) {
      const f = this.faces[at];
      if (f !== undefined) {
        f.bits |= bits;
      }
    }
  }

  mark(from: number, to: number): void {
    for (let at = Math.min(from, to); at < to; at++) {
      this.cells[at] = { t: "mark" };
      const f = this.faces[at];
      if (f !== undefined) {
        f.bits |= F.MARK;
      }
    }
  }

  glyph(from: number, to: number, g: Glyph, bits: number): void {
    for (let at = from; at < to; at++) {
      this.cells[at] = at === from ? { t: "glyph", glyph: g } : { t: "more" };
      const f = this.faces[at];
      if (f !== undefined) {
        f.bits |= bits;
      }
    }
  }

  cellIsText(at: number): boolean {
    return (this.cells[at] ?? { t: "text" }).t === "text";
  }

  finish(): [Span[], Link[]] {
    const spans: Span[] = [];
    this.cells.forEach((cell, at) => {
      const face = this.face(at);
      let role: Role;
      if (cell.t === "text") {
        role = { t: "text" };
      } else if (cell.t === "mark") {
        role = { t: "mark" };
      } else if (cell.t === "glyph") {
        role = { t: "glyph", glyph: cell.glyph };
      } else {
        const last = spans[spans.length - 1];
        if (last !== undefined) {
          last.end = at + 1;
        }
        return;
      }
      const last = spans[spans.length - 1];
      if (last !== undefined && roleEq(last.role, role) && faceEq(last.face, face) && role.t !== "glyph") {
        last.end = at + 1;
      } else {
        spans.push({ start: at, end: at + 1, face: { ...face }, role });
      }
    });
    return [spans, this.links];
  }
}

function hasInlineMarkup(text: string): boolean {
  return /[*_~`[\\<=%$&]/.test(text);
}

export function codeSpans(len: number, tokens: ReadonlyArray<readonly [number, Rgb]>): Span[] {
  const face = faceOf(F.CODE);
  const spans: Span[] = [];
  let at = 0;
  for (const [chars, color] of tokens) {
    const end = Math.min(at + chars, len);
    if (end > at) {
      const f: Face = { ...face, color };
      const last = spans[spans.length - 1];
      if (last !== undefined && faceEq(last.face, f)) {
        last.end = end;
      } else {
        spans.push({ start: at, end, face: f, role: { t: "text" } });
      }
    }
    at = end;
  }
  if (at < len) {
    spans.push({ start: at, end: len, face, role: { t: "text" } });
  }
  return spans;
}

export function spans(text: string, kind: LineKind, depth: number, inComment: boolean): Span[] {
  return spansAndLinks(text, kind, depth, inComment)[0];
}

export function spansAndLinks(text: string, kind: LineKind, depth: number, inComment: boolean): [Span[], Link[]] {
  const chars = Array.from(text);
  const len = chars.length;
  if (len === 0) {
    return [[], []];
  }
  const canvas = new Canvas(len);
  let indent = 0;
  while (indent < len && (chars[indent] === " " || chars[indent] === "\t")) {
    indent++;
  }
  let content = 0;
  switch (kind.t) {
    case "heading": {
      for (const f of canvas.faces) {
        f.heading = kind.level;
      }
      const hashes = indent + kind.level;
      let gap = 0;
      while (hashes + gap < len && (chars[hashes + gap] === " " || chars[hashes + gap] === "\t")) {
        gap++;
      }
      content = Math.min(hashes + gap, len);
      canvas.mark(indent, content);
      break;
    }
    case "listItem":
    case "task":
      content = listMarkup(chars, indent, depth, canvas);
      break;
    case "quote": {
      let at = indent;
      while (at < len && chars[at] === ">") {
        canvas.glyph(at, at + 1, { t: "quoteBar" }, F.QUOTE);
        at += 1;
        if (at < len && chars[at] === " ") {
          at += 1;
        }
        content = at;
        let gap = 0;
        while (gap < 3 && chars[at + gap] === " ") {
          gap++;
        }
        if (chars[at + gap] === ">") {
          at += gap;
        }
      }
      canvas.add(0, len, F.QUOTE);
      const start = calloutHeaderAt(chars, canvas);
      if (start !== null) {
        content = start;
      }
      if (depth > 0) {
        let marker = content;
        while (marker < len && (chars[marker] === " " || chars[marker] === "\t")) {
          marker++;
        }
        content = listMarkup(chars, marker, depth, canvas);
      }
      break;
    }
    case "rule":
      canvas.glyph(indent, len, { t: "rule" }, F.RULE);
      return canvas.finish();
    case "fenceOpen":
    case "fenceClose":
      canvas.add(0, len, F.CODE);
      canvas.mark(0, len);
      return canvas.finish();
    case "fenceBody":
      canvas.add(0, len, F.CODE);
      return canvas.finish();
    default:
      break;
  }
  const rest = chars.slice(content).join("");
  if (hasInlineMarkup(rest)) {
    inline(rest, content, canvas);
  }
  bareUrls(rest, content, canvas);
  footnotes(chars, content, canvas);
  tags(chars, content, canvas);
  if (inComment || rest.includes("%%")) {
    comments(chars, inComment, canvas);
  }
  canvas.links = canvas.links.filter((link) => !faceHas(canvas.face(link.start), F.COMMENT));
  return canvas.finish();
}

function addressKind(address: string): [LinkKind, string] | null {
  const lower = address.toLowerCase();
  const md = lower.indexOf(".md");
  const note = address.startsWith("#") || (md >= 0 && (lower[md + 3] === undefined || lower[md + 3] === "#"));
  if (note) {
    const decoded = decodeUriComponent(address) ?? address;
    const dl = decoded.toLowerCase();
    const at = dl.indexOf(".md");
    const target = at >= 0 && (dl[at + 3] === undefined || dl[at + 3] === "#") ? decoded.slice(0, at) + decoded.slice(at + 3) : decoded;
    return ["internal", target];
  }
  return lower.startsWith("http://") || lower.startsWith("https://") ? ["external", address] : null;
}

function listMarkup(chars: string[], at: number, depth: number, canvas: Canvas): number {
  const len = chars.length;
  let markerEnd = at;
  while (markerEnd < len && chars[markerEnd] !== " " && chars[markerEnd] !== "\t") {
    markerEnd++;
  }
  let content = markerEnd;
  while (content < len && (chars[content] === " " || chars[content] === "\t")) {
    content++;
  }
  const c3 = chars[content + 3];
  const boxed =
    content > markerEnd &&
    content + 3 <= len &&
    chars[content] === "[" &&
    " xX".includes(chars[content + 1] ?? "?") &&
    chars[content + 2] === "]" &&
    (c3 === undefined || c3 === " " || c3 === "\t");
  const bullet = markerEnd === at + 1 && (chars[at] === "-" || chars[at] === "*" || chars[at] === "+");
  if (bullet && boxed) {
    canvas.add(at, markerEnd, F.LIST_MARK);
    canvas.mark(at, content);
  } else if (bullet) {
    canvas.glyph(at, markerEnd, { t: "bullet", hollow: depth % 2 === 0 && depth > 0 }, F.LIST_MARK);
  } else {
    canvas.add(at, markerEnd, F.LIST_MARK);
  }
  if (boxed) {
    const checked = chars[content + 1] !== " ";
    canvas.glyph(content, content + 3, { t: "checkbox", checked }, F.CHECKBOX);
    content += 3;
    if (checked) {
      canvas.add(content, len, F.DONE);
    }
  }
  return content;
}

function runOf(text: string, from: number, c: string, max: number): number {
  let n = 0;
  while (n < max && text[from + n] === c) {
    n++;
  }
  return n;
}

function inline(rest: string, base: number, canvas: Canvas): void {
  const LEAD = 2;
  const source = `a ${rest}`;
  const table = new Uint32Array(rest.length + 1);
  let count = 0;
  for (let i = 0; i < rest.length; i++) {
    table[i] = count;
    const code = rest.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < rest.length) {
      table[i + 1] = count;
      i++;
    }
    count++;
  }
  table[rest.length] = count;
  const at = (u: number): number => base + (table[Math.min(Math.max(0, u - LEAD), rest.length)] ?? 0);
  const links: Array<{ from: number; textEnd: number; type: LinkType; slot: number | null }> = [];
  for (const ev of inlineEvents(source)) {
    if (ev.start < LEAD) {
      continue;
    }
    const from = at(ev.start);
    const to = at(ev.end);
    const first = ev.start - LEAD;
    const last = ev.end - LEAD;
    const open = links[links.length - 1];
    if (open !== undefined && ev.t !== "endLink") {
      open.textEnd = Math.max(open.textEnd, to);
    }
    if (ev.t === "start" && ev.tag === "strong") {
      canvas.add(from, to, F.BOLD);
      canvas.mark(from, from + 2);
      canvas.mark(to - 2, to);
    } else if (ev.t === "start" && ev.tag === "emphasis") {
      canvas.add(from, to, F.ITALIC);
      canvas.mark(from, from + 1);
      canvas.mark(to - 1, to);
    } else if (ev.t === "start" && ev.tag === "strikethrough") {
      const width = Math.max(1, runOf(rest, first, "~", 2));
      canvas.add(from, to, F.STRIKE);
      canvas.mark(from, from + width);
      canvas.mark(to - width, to);
    } else if (ev.t === "code") {
      const ticks = Math.max(1, runOf(rest, first, "`", last - first));
      canvas.add(from, to, F.CODE);
      canvas.mark(from, from + ticks);
      canvas.mark(Math.max(to - ticks, from), to);
    } else if (ev.t === "math") {
      canvas.add(from, to, F.MATH);
    } else if (ev.t === "startLink" && !ev.image) {
      canvas.add(from, to, F.LINK);
      let found: [LinkKind, string, [number, number], boolean] | null = null;
      const type = ev.type;
      if (type.t === "wiki") {
        canvas.mark(from, from + 2);
        canvas.mark(to - 2, to);
        const inner = rest.slice(first + 2, last - 2);
        const pipe = type.hasPothole ? inner.indexOf("|") : -1;
        let textFrom = from + 2;
        if (pipe >= 0) {
          const after = at(ev.start + 2 + pipe + 1);
          canvas.mark(from, after);
          textFrom = after;
        }
        const target = (pipe >= 0 ? inner.slice(0, pipe) : inner).trim();
        found = ["wiki", target, [textFrom, to - 2], pipe >= 0];
      } else if (type.t === "autolink" || type.t === "email") {
        canvas.mark(from, from + 1);
        canvas.mark(to - 1, to);
        const k = addressKind(ev.url);
        if (k !== null) {
          found = [k[0], k[1], [from + 1, to - 1], false];
        }
      } else {
        canvas.mark(from, from + 1);
        const k = addressKind(ev.url);
        if (k !== null) {
          found = [k[0], k[1], [from + 1, from + 1], false];
        }
      }
      let slot: number | null = null;
      if (found !== null) {
        canvas.links.push({ start: from, end: to, text: found[2], kind: found[0], target: found[1], alias: found[3] });
        slot = canvas.links.length - 1;
      }
      links.push({ from, textEnd: from + 1, type, slot });
    } else if (ev.t === "endLink" && !ev.image) {
      const l = links.pop();
      if (l !== undefined && l.type.t !== "wiki" && l.type.t !== "autolink" && l.type.t !== "email") {
        canvas.mark(l.textEnd, to);
        if (l.slot !== null) {
          const link = canvas.links[l.slot];
          if (link !== undefined) {
            link.text = [link.text[0], l.textEnd];
          }
        }
      }
    } else if (ev.t === "startLink" && ev.image) {
      canvas.add(from, to, F.LINK);
      const source2 = rest.slice(first, last);
      if (ev.type.t === "wiki") {
        if (last - first >= 5) {
          const inner = rest.slice(first + 3, last - 2);
          const target = (inner.split("|")[0] ?? inner).trim();
          canvas.links.push({ start: from, end: to, text: [from + 3, to - 2], kind: "embed", target, alias: inner.includes("|") });
        }
      } else {
        const close = source2.lastIndexOf("](");
        if (close >= 0 && source2.startsWith("![") && source2.endsWith(")")) {
          const alt = source2.slice(2, close);
          const label = parseEmbedAlt(alt).label;
          const first2 = embedsIn(source2)[0];
          const kind: Kind = first2 === undefined ? "image" : embedKind(first2);
          canvas.glyph(from, from + 2, { t: "embed", kind }, 0);
          if (label.startsWith(PDF_MARK)) {
            const after = label.slice(PDF_MARK.length);
            const shown = after.replace(/^\s+/u, "");
            const hidden = label.length - shown.length;
            canvas.mark(from + 2, at(ev.start + 2 + hidden));
          }
          canvas.mark(at(ev.start + 2 + label.length), to);
        }
      }
    }
  }
  const line = Array.from(rest);
  let index = 0;
  while (index + 1 < line.length) {
    const c = line[index];
    const position = base + index;
    if (c === "\\" && isAsciiPunct(line[index + 1]) && !faceHas(canvas.face(position), F.CODE | F.MATH)) {
      canvas.mark(position, position + 1);
      index += 2;
    } else {
      index += 1;
    }
  }
  highlights(rest, base, canvas);
}

function isAsciiPunct(c: string | undefined): boolean {
  return c !== undefined && /^[!-/:-@[-`{-~]$/.test(c);
}

function isWordAscii(c: string | undefined): boolean {
  return c !== undefined && /^[A-Za-z0-9_]$/.test(c);
}

function bareUrls(rest: string, base: number, canvas: Canvas): void {
  if (!rest.includes("www.") && !rest.includes("://")) {
    return;
  }
  const cs = Array.from(rest);
  const host = (c: string | undefined): boolean => isWordAscii(c) || c === "-";
  const starts = (at: number, text: string): boolean => cs.slice(at, at + text.length).join("") === text;
  let at = 0;
  while (at < cs.length) {
    const prefix = ["https://", "http://", "www."].find((p) => starts(at, p));
    if (prefix === undefined || !(at === 0 || !isWordAscii(cs[at - 1]))) {
      at += 1;
      continue;
    }
    if (faceHas(canvas.face(base + at), F.CODE | F.MATH | F.LINK | F.COMMENT)) {
      at += 1;
      continue;
    }
    const from = at + prefix.length;
    let end = from;
    const labels: Array<[number, number]> = [];
    for (;;) {
      let label = 0;
      while (host(cs[end + label])) {
        label++;
      }
      if (label === 0) {
        end -= labels.length > 0 ? 1 : 0;
        break;
      }
      labels.push([end, end + label]);
      end += label;
      if (cs[end] === ".") {
        end += 1;
      } else {
        break;
      }
    }
    const named = labels.length >= 2 && !labels.slice(-2).some(([a, b]) => cs.slice(a, b).includes("_"));
    if (!named) {
      at += 1;
      continue;
    }
    if (cs[end] === "/") {
      while (end < cs.length && !/^\s$/u.test(cs[end] ?? "") && cs[end] !== "<") {
        end++;
      }
    }
    while (end > from) {
      const lastC = cs[end - 1] ?? "";
      const countOf = (c: string): number => cs.slice(from, end).filter((o) => o === c).length;
      if ("?!.,:*_~".includes(lastC) || (lastC === ")" && countOf(")") > countOf("("))) {
        end -= 1;
      } else if (lastC === ";") {
        let body = 0;
        for (let k = end - 2; k >= from && (isWordAscii(cs[k]) || cs[k] === "#"); k--) {
          body++;
        }
        const amp = end - 1 - body;
        if (body > 0 && amp > from && cs[amp - 1] === "&") {
          end = amp - 1;
        } else {
          break;
        }
      } else {
        break;
      }
    }
    const address = cs.slice(at, end).join("");
    const target = prefix === "www." ? `https://${address}` : address;
    canvas.add(base + at, base + end, F.LINK);
    const start = base + at;
    const stop = base + end;
    let slot = 0;
    while (slot < canvas.links.length && (canvas.links[slot]?.start ?? 0) < start) {
      slot++;
    }
    canvas.links.splice(slot, 0, { start, end: stop, text: [start, stop], kind: "external", target, alias: false });
    at = Math.max(end, at + 1);
  }
}

function calloutHeaderAt(chars: string[], canvas: Canvas): number | null {
  if (chars[0] !== ">") {
    return null;
  }
  let at = 1;
  while (at < chars.length && /^\s$/u.test(chars[at] ?? "")) {
    at++;
  }
  if (chars[at] !== "[" || chars[at + 1] !== "!") {
    return null;
  }
  const kindFrom = at + 2;
  let kindTo = kindFrom;
  while (isWordAscii(chars[kindTo])) {
    kindTo++;
  }
  if (kindTo === kindFrom || chars[kindTo] !== "]") {
    return null;
  }
  at = kindTo + 1;
  if (chars[at] === "+" || chars[at] === "-") {
    at += 1;
  }
  const syntaxEnd = at;
  let title = syntaxEnd;
  while (title < chars.length && /^\s$/u.test(chars[title] ?? "")) {
    title++;
  }
  const kind = calloutOf(chars.slice(kindFrom, kindTo).join(""));
  const titled = title < chars.length;
  const color = calloutHeader(kind);
  for (let i = 0; i < syntaxEnd; i++) {
    canvas.cells[i] = i === 0 ? { t: "glyph", glyph: { t: "callout", kind, titled } } : { t: "more" };
    canvas.faces[i] = { bits: F.CALLOUT | F.QUOTE, heading: 0, color };
  }
  canvas.mark(syntaxEnd, title);
  for (let i = title; i < chars.length; i++) {
    const f = canvas.faces[i];
    if (f !== undefined) {
      f.bits |= F.CALLOUT | F.QUOTE;
      f.color = color;
    }
  }
  return title;
}

function footnotes(chars: string[], base: number, canvas: Canvas): void {
  const len = chars.length;
  let any = false;
  for (let i = Math.min(base, len); i + 1 < len; i++) {
    if (chars[i] === "[" && chars[i + 1] === "^") {
      any = true;
      break;
    }
  }
  if (!any) {
    return;
  }
  let at = base;
  while (at + 3 < len + 1) {
    if (!(chars[at] === "[" && chars[at + 1] === "^")) {
      at += 1;
      continue;
    }
    const idFrom = at + 2;
    let idTo = idFrom;
    while (idTo < len && chars[idTo] !== "]") {
      idTo++;
    }
    if (idTo >= len || idTo === idFrom) {
      at += 1;
      continue;
    }
    let quiet = false;
    for (let i = at; i <= idTo; i++) {
      if (!canvas.cellIsText(i) || faceHas(canvas.face(i), F.CODE | F.MATH | F.LINK)) {
        quiet = true;
        break;
      }
    }
    if (quiet) {
      at = idTo + 1;
      continue;
    }
    canvas.mark(at, idFrom);
    canvas.add(idFrom, idTo, F.FOOTNOTE);
    canvas.mark(idTo, idTo + 1);
    at = idTo + 1;
  }
}

function tags(chars: string[], base: number, canvas: Canvas): void {
  const len = chars.length;
  if (!chars.slice(Math.min(base, len)).includes("#")) {
    return;
  }
  let at = base;
  while (at < len) {
    const starts = chars[at] === "#" && isWordAscii(chars[at + 1]) && (at === 0 || !(isWordAscii(chars[at - 1]) || chars[at - 1] === "&"));
    if (!starts) {
      at += 1;
      continue;
    }
    let end = at + 1;
    while (end < len && (isWordAscii(chars[end]) || chars[end] === "/" || chars[end] === "-")) {
      end++;
    }
    let quiet = false;
    for (let i = at; i < end; i++) {
      if (!canvas.cellIsText(i) || faceHas(canvas.face(i), F.CODE | F.MATH | F.LINK | F.COMMENT)) {
        quiet = true;
        break;
      }
    }
    if (!quiet) {
      canvas.add(at, end, F.TAG);
    }
    at = end;
  }
}

function highlights(rest: string, base: number, canvas: Canvas): void {
  if (!rest.includes("==")) {
    return;
  }
  const cs = Array.from(rest);
  const is = (at: number, c: string): boolean => cs[at] === c && !faceHas(canvas.face(base + at), F.CODE);
  let at = 0;
  const found: Array<[number, number]> = [];
  while (at + 1 < cs.length) {
    if (!(is(at, "=") && is(at + 1, "="))) {
      at += 1;
      continue;
    }
    let end = at + 2;
    for (;;) {
      if (end >= cs.length) {
        break;
      }
      if (!is(end, "=")) {
        end += 1;
      } else if (end + 1 < cs.length && !is(end + 1, "=")) {
        end += 2;
      } else {
        break;
      }
    }
    if (end > at + 2 && is(end, "=") && is(end + 1, "=")) {
      found.push([at, end + 2]);
      at = end + 2;
    } else {
      at += 1;
    }
  }
  for (const [from, to] of found) {
    canvas.add(base + from, base + to, F.HIGHLIGHT);
    canvas.mark(base + from, base + from + 2);
    canvas.mark(base + to - 2, base + to);
  }
}

function comments(chars: string[], openIn: boolean, canvas: Canvas): void {
  let open = openIn;
  const len = chars.length;
  let from = 0;
  let at = 0;
  while (at < len) {
    const delimiter = at + 1 < len && chars[at] === "%" && chars[at + 1] === "%" && !faceHas(canvas.face(at), F.CODE);
    if (!delimiter) {
      at += 1;
      continue;
    }
    if (open) {
      canvas.add(from, at + 2, F.COMMENT);
      canvas.mark(from, at + 2);
    } else {
      from = at;
    }
    open = !open;
    at += 2;
  }
  if (open) {
    canvas.add(from, len, F.COMMENT);
    canvas.mark(from, len);
  }
}
