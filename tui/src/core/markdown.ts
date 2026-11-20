export type LinkType =
  | { t: "inline" }
  | { t: "autolink" }
  | { t: "email" }
  | { t: "wiki"; hasPothole: boolean };

type Body =
  | { t: "text" }
  | { t: "synth" }
  | { t: "maybeEmphasis"; count: number; canOpen: boolean; canClose: boolean }
  | { t: "maybeMath"; canOpen: boolean; canClose: boolean; brace: number }
  | { t: "maybeCode"; count: number; backslash: boolean }
  | { t: "maybeHtml" }
  | { t: "maybeLinkOpen" }
  | { t: "maybeImage" }
  | { t: "maybeLinkClose"; couldBeRef: boolean }
  | { t: "code" }
  | { t: "math"; display: boolean }
  | { t: "inlineHtml" }
  | { t: "link"; link: number }
  | { t: "image"; link: number }
  | { t: "strong" }
  | { t: "emphasis" }
  | { t: "strikethrough" }
  | { t: "hardBreak" }
  | { t: "paragraph" };

type Node = { start: number; end: number; body: Body; next: number | null; child: number | null };

type LinkDef = { type: LinkType; url: string };

export type InlineEvent =
  | { t: "start"; tag: "strong" | "emphasis" | "strikethrough"; start: number; end: number }
  | { t: "end"; tag: "strong" | "emphasis" | "strikethrough"; start: number; end: number }
  | { t: "startLink"; image: boolean; type: LinkType; url: string; start: number; end: number }
  | { t: "endLink"; image: boolean; start: number; end: number }
  | { t: "code"; start: number; end: number }
  | { t: "math"; display: boolean; start: number; end: number }
  | { t: "text"; start: number; end: number }
  | { t: "html"; start: number; end: number }
  | { t: "break"; start: number; end: number };

const TEXT: Body = { t: "text" };

function isAsciiPunct(c: string | undefined): boolean {
  return c !== undefined && c.length === 1 && /[!-/:-@[-`{-~]/.test(c);
}

function isPunct(c: string): boolean {
  const cp = c.codePointAt(0) ?? 0;
  if (cp < 128) {
    return isAsciiPunct(c);
  }
  return /^[\p{P}\p{S}]$/u.test(c);
}

function isWs(c: string): boolean {
  return /^\s$/u.test(c);
}

function isAsciiWs(c: string | undefined): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\r" || c === "\v" || c === "\f";
}

function prevChar(s: string, ix: number): string {
  const cp = s.codePointAt(ix - 1) ?? 0;
  if (cp >= 0xdc00 && cp <= 0xdfff && ix >= 2) {
    return s.slice(ix - 2, ix);
  }
  return s.slice(ix - 1, ix);
}

function nextChar(s: string, ix: number): string | null {
  if (ix >= s.length) {
    return null;
  }
  const cp = s.codePointAt(ix) ?? 0;
  return String.fromCodePoint(cp);
}

function canOpenRun(s: string, ix: number, runLen: number): boolean {
  const next = nextChar(s, ix + runLen);
  if (next === null) {
    return false;
  }
  if (isWs(next)) {
    return false;
  }
  if (ix === 0) {
    return true;
  }
  const delim = s[ix];
  if (delim === "*" && !isPunct(next)) {
    return true;
  }
  if (delim === "~" && runLen > 1) {
    return true;
  }
  const prev = prevChar(s, ix);
  if (delim === "~" && prev === "~" && !isPunct(next)) {
    return true;
  }
  return isWs(prev) || isPunct(prev);
}

function canCloseRun(s: string, ix: number, runLen: number): boolean {
  if (ix === 0) {
    return false;
  }
  const prev = prevChar(s, ix);
  if (isWs(prev)) {
    return false;
  }
  const next = nextChar(s, ix + runLen);
  if (next === null) {
    return true;
  }
  const delim = s[ix];
  if ((delim === "*" || (delim === "~" && runLen > 1)) && !isPunct(prev)) {
    return true;
  }
  if (delim === "~" && prev === "~") {
    return true;
  }
  return isWs(next) || isPunct(next);
}

const NAMED: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0", copy: "©", reg: "®", hellip: "…", mdash: "—", ndash: "–" };

export function scanEntity(s: string, ix: number): [number, string | null] {
  let end = ix + 1;
  if (s[end] === "#") {
    end += 1;
    let digits = "";
    let hex = false;
    if (s[end] === "x" || s[end] === "X") {
      hex = true;
      end += 1;
      while (digits.length < 6 && /[0-9a-fA-F]/.test(s[end] ?? "")) {
        digits += s[end] ?? "";
        end++;
      }
    } else {
      while (digits.length < 7 && /[0-9]/.test(s[end] ?? "")) {
        digits += s[end] ?? "";
        end++;
      }
    }
    if (digits === "" || s[end] !== ";") {
      return [0, null];
    }
    const cp = parseInt(digits, hex ? 16 : 10);
    const valid = cp > 0 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff);
    return [end + 1 - ix, valid ? String.fromCodePoint(cp) : "\ufffd"];
  }
  while (/[A-Za-z0-9]/.test(s[end] ?? "")) {
    end++;
  }
  if (s[end] === ";") {
    const v = NAMED[s.slice(ix + 1, end)];
    if (v !== undefined) {
      return [end + 1 - ix, v];
    }
  }
  return [0, null];
}

function unescape(input: string): string {
  let out = "";
  let i = 0;
  while (i < input.length) {
    const c = input[i];
    if (c === "\\" && isAsciiPunct(input[i + 1])) {
      out += input[i + 1] ?? "";
      i += 2;
    } else if (c === "&") {
      const [n, v] = scanEntity(input, i);
      if (v !== null) {
        out += v;
        i += n;
      } else {
        out += c;
        i++;
      }
    } else if (c === "\r") {
      i++;
    } else {
      out += c ?? "";
      i++;
    }
  }
  return out;
}

function scanLinkDest(s: string, start: number): [number, string] | null {
  let i = 0;
  if (s[start] === "<") {
    i = 1;
    while (start + i < s.length) {
      const c = s[start + i];
      if (c === "\n" || c === "\r" || c === "<") {
        return null;
      }
      if (c === ">") {
        return [i + 1, s.slice(start + 1, start + i)];
      }
      if (c === "\\" && start + i + 1 < s.length && isAsciiPunct(s[start + i + 1])) {
        i += 1;
      }
      i += 1;
    }
    return null;
  }
  let nest = 0;
  while (start + i < s.length) {
    const c = s[start + i] ?? "";
    const code = c.charCodeAt(0);
    if (code <= 0x20) {
      break;
    }
    if (c === "(") {
      if (nest > 32) {
        return null;
      }
      nest += 1;
    } else if (c === ")") {
      if (nest === 0) {
        break;
      }
      nest -= 1;
    } else if (c === "\\" && start + i + 1 < s.length && isAsciiPunct(s[start + i + 1])) {
      i += 1;
    }
    i += 1;
  }
  if (nest !== 0) {
    return null;
  }
  return [i, s.slice(start, start + i)];
}

function scanLinkTitle(s: string, start: number): number | null {
  const open = s[start];
  if (open !== "'" && open !== '"' && open !== "(") {
    return null;
  }
  const close = open === "(" ? ")" : open;
  let i = start + 1;
  while (i < s.length) {
    const c = s[i];
    if (c === close) {
      return i - start + 1;
    }
    if (c === open) {
      return null;
    }
    if (c === "\\" && i + 1 < s.length && isAsciiPunct(s[i + 1])) {
      i += 1;
    }
    i += 1;
  }
  return null;
}

function skipWsNoNl(s: string, ix: number): number {
  let i = ix;
  while (s[i] === " " || s[i] === "\t" || s[i] === "\v" || s[i] === "\f") {
    i++;
  }
  return i;
}

function scanInlineLink(s: string, ixIn: number): [number, string] | null {
  if (s[ixIn] !== "(") {
    return null;
  }
  let ix = skipWsNoNl(s, ixIn + 1);
  const dest = scanLinkDest(s, ix);
  if (dest === null) {
    return null;
  }
  const url = unescape(dest[1]);
  ix += dest[0];
  ix = skipWsNoNl(s, ix);
  const title = scanLinkTitle(s, ix);
  if (title !== null) {
    ix += title;
    ix = skipWsNoNl(s, ix);
  }
  if (s[ix] !== ")") {
    return null;
  }
  return [ix + 1, url];
}

function isAlpha(c: string | undefined): boolean {
  return c !== undefined && /^[A-Za-z]$/.test(c);
}

function isAlnum(c: string | undefined): boolean {
  return c !== undefined && /^[A-Za-z0-9]$/.test(c);
}

function scanUri(s: string, start: number): [number, string] | null {
  if (!isAlpha(s[start])) {
    return null;
  }
  let i = 1;
  while (start + i < s.length) {
    const c = s[start + i] ?? "";
    i += 1;
    if (isAlnum(c) || c === "." || c === "-" || c === "+") {
      continue;
    }
    if (c === ":") {
      break;
    }
    return null;
  }
  if (i < 3 || i > 33) {
    return null;
  }
  while (start + i < s.length) {
    const c = s[start + i] ?? "";
    if (c === ">") {
      return [start + i + 1, s.slice(start, start + i)];
    }
    if (c.charCodeAt(0) <= 0x20 || c === "<") {
      return null;
    }
    i += 1;
  }
  return null;
}

function scanEmail(s: string, start: number): [number, string] | null {
  let i = 0;
  let at = false;
  while (start + i < s.length) {
    const c = s[start + i] ?? "";
    i += 1;
    if (isAlnum(c) || ".!#$%&'*+/=?^_`{|}~-".includes(c)) {
      continue;
    }
    if (c === "@" && i > 1) {
      at = true;
      break;
    }
    return null;
  }
  if (!at) {
    return null;
  }
  for (;;) {
    const labelStart = i;
    let fresh = true;
    while (start + i < s.length) {
      const c = s[start + i];
      if (isAlnum(c)) {
        fresh = false;
        i += 1;
        continue;
      }
      if (c === "-") {
        if (fresh) {
          return null;
        }
        fresh = false;
        i += 1;
        continue;
      }
      break;
    }
    if (i === labelStart || i - labelStart > 63 || s[start + i - 1] === "-") {
      return null;
    }
    if (s[start + i] !== ".") {
      break;
    }
    i += 1;
  }
  if (s[start + i] !== ">") {
    return null;
  }
  return [start + i + 1, s.slice(start, start + i)];
}

function scanAutolink(s: string, start: number): [number, string, LinkType] | null {
  const u = scanUri(s, start);
  if (u !== null) {
    return [u[0], u[1], { t: "autolink" }];
  }
  const e = scanEmail(s, start);
  if (e !== null) {
    return [e[0], e[1], { t: "email" }];
  }
  return null;
}

type Guard = { comment: number; cdata: number; declaration: number; processing: number };

function scanHtmlTag(s: string, from: number): number | null {
  let i = from + 1;
  let close = 0;
  if (s[i] === "/") {
    close = 1;
    i++;
  }
  let l = 0;
  while (isAlpha(s[i + l])) {
    l++;
  }
  if (l === 0) {
    return null;
  }
  i += l;
  while (isAlnum(s[i]) || s[i] === "-") {
    i++;
  }
  if (close === 0) {
    for (;;) {
      const old = i;
      while (s[i] === " " || s[i] === "\t") {
        i++;
      }
      if (s[i] === "/" || s[i] === ">") {
        break;
      }
      if (old === i) {
        return null;
      }
      const c = s[i];
      if (!(isAlpha(c) || c === "_" || c === ":")) {
        return null;
      }
      i++;
      while (isAlnum(s[i]) || s[i] === "_" || s[i] === "." || s[i] === ":" || s[i] === "-") {
        i++;
      }
      const after = i;
      let j = i;
      while (isAsciiWs(s[j])) {
        j++;
      }
      if (s[j] === "=") {
        j = after;
        while (isAsciiWs(s[j])) {
          j++;
        }
        j += 1;
        while (isAsciiWs(s[j])) {
          j++;
        }
        const q = s[j];
        if (q === '"' || q === "'") {
          j++;
          let found = false;
          while (j < s.length) {
            if (s[j] === q) {
              j++;
              found = true;
              break;
            }
            j++;
          }
          if (!found) {
            return null;
          }
        } else if (q === undefined || " =><`\n\r".includes(q)) {
          return null;
        } else {
          while (j < s.length && !" \t\n\r\"'=<>`".includes(s[j] ?? "")) {
            j++;
          }
        }
        i = j;
      } else {
        i = after;
      }
    }
  }
  while (s[i] === " " || s[i] === "\t") {
    i++;
  }
  if (close === 0 && s[i] === "/") {
    i++;
  }
  if (s[i] !== ">") {
    return null;
  }
  return i + 1;
}

function scanInlineHtml(s: string, ix: number, guard: Guard): number | null {
  const c = s[ix];
  if (c === undefined) {
    return null;
  }
  if (c === "!") {
    let i = ix + 1;
    const d = s[i];
    if (d === undefined) {
      return null;
    }
    i += 1;
    if (d === "-" && i > guard.comment) {
      if (s[i] !== "-") {
        return null;
      }
      i -= 1;
      for (;;) {
        const x = s.indexOf("-", i);
        if (x < 0) {
          return null;
        }
        i = x + 1;
        guard.comment = i;
        if (s[i] === "-" && s[i + 1] === ">") {
          return i + 2;
        }
      }
    }
    if (d === "[" && s.startsWith("CDATA[", i) && i > guard.cdata) {
      i += 6;
      const x = s.indexOf("]", i);
      i = x < 0 ? s.length : x;
      let n = 0;
      while (s[i + n] === "]") {
        n++;
      }
      i += n;
      if (n === 0 || s[i] !== ">") {
        guard.cdata = i;
        return null;
      }
      return i + 1;
    }
    if (isAlpha(d) && i > guard.declaration) {
      const x = s.indexOf(">", i);
      i = x < 0 ? s.length : x;
      if (s[i] !== ">") {
        guard.declaration = i;
        return null;
      }
      return i + 1;
    }
    return null;
  }
  if (c === "?") {
    let i = ix + 1;
    if (i <= guard.processing) {
      return null;
    }
    for (;;) {
      const x = s.indexOf("?", i);
      if (x < 0) {
        break;
      }
      i = x + 1;
      if (s[i] === ">") {
        return i + 1;
      }
    }
    guard.processing = i;
    return null;
  }
  return scanHtmlTag(s, ix - 1);
}

type InlineEl = { start: number; count: number; runLength: number; c: string; both: boolean };

type LinkStackTy = "link" | "image" | "disabled";

class LinkStack {
  inner: Array<{ node: number; ty: LinkStackTy }> = [];
  disabledIx = 0;

  push(el: { node: number; ty: LinkStackTy }): void {
    this.inner.push(el);
  }

  pop(): { node: number; ty: LinkStackTy } | undefined {
    const el = this.inner.pop();
    this.disabledIx = Math.min(this.disabledIx, this.inner.length);
    return el;
  }

  clear(): void {
    this.inner = [];
    this.disabledIx = 0;
  }

  disableAll(): void {
    for (let i = this.disabledIx; i < this.inner.length; i++) {
      const el = this.inner[i];
      if (el !== undefined && el.ty === "link") {
        el.ty = "disabled";
      }
    }
    this.disabledIx = this.inner.length;
  }
}

class Parser {
  readonly s: string;
  nodes: Node[] = [];
  links: LinkDef[] = [];
  guard: Guard = { comment: 0, cdata: 0, declaration: 0, processing: 0 };
  linkStack = new LinkStack();
  wikiStack = new LinkStack();
  inlineStack: InlineEl[] = [];
  lowerBounds = [0, 0, 0, 0, 0, 0, 0, 0, 0];
  root: number;

  constructor(s: string) {
    this.s = s;
    this.root = this.alloc({ start: 0, end: s.length, body: { t: "paragraph" }, next: null, child: null });
    this.firstPass();
  }

  alloc(n: Node): number {
    this.nodes.push(n);
    return this.nodes.length - 1;
  }

  node(ix: number): Node {
    const n = this.nodes[ix];
    if (n === undefined) {
      return { start: 0, end: 0, body: TEXT, next: null, child: null };
    }
    return n;
  }

  private firstPass(): void {
    const s = this.s;
    let last: number | null = null;
    const append = (start: number, end: number, body: Body): void => {
      const ix = this.alloc({ start, end, body, next: null, child: null });
      if (last === null) {
        this.node(this.root).child = ix;
      } else {
        this.node(last).next = ix;
      }
      last = ix;
    };
    const appendText = (start: number, end: number): void => {
      if (end > start) {
        if (last !== null) {
          const n = this.node(last);
          if (n.body.t === "text" && n.end === start) {
            n.end = end;
            return;
          }
        }
        append(start, end, TEXT);
      }
    };
    let begin = 0;
    const braceStack: number[] = [];
    let braceNext = 0;
    const MAX = 25;
    let ix = 0;
    while (ix < s.length) {
      const c = s[ix];
      if (c === "\\") {
        if (ix + 1 < s.length && isAsciiPunct(s[ix + 1])) {
          appendText(begin, ix);
          if (s[ix + 1] === "`") {
            let count = 1;
            while (s[ix + 1 + count] === "`") {
              count++;
            }
            append(ix + 1, ix + count + 1, { t: "maybeCode", count, backslash: true });
            begin = ix + 1 + count;
            ix += count + 1;
          } else {
            begin = ix + 1;
            ix += 2;
          }
          continue;
        }
        ix += 1;
        continue;
      }
      if (c === "*" || c === "_" || c === "~") {
        let count = 1;
        while (s[ix + count] === c) {
          count++;
        }
        const canOpen = canOpenRun(s, ix, count);
        const canClose = canCloseRun(s, ix, count);
        const valid = c !== "~" || count <= 2;
        if ((canOpen || canClose) && valid) {
          appendText(begin, ix);
          for (let i = 0; i < count; i++) {
            append(ix + i, ix + i + 1, { t: "maybeEmphasis", count: count - i, canOpen, canClose });
          }
          begin = ix + count;
        }
        ix += count;
        continue;
      }
      if (c === "$") {
        const nx = s[ix + 1];
        const canOpen = nx === undefined ? false : !isAsciiWs(nx);
        const pv = ix > 0 ? s[ix - 1] : undefined;
        const canClose = ix > 0 && pv !== undefined && !isAsciiWs(pv);
        let brace: number;
        if (braceStack.length > MAX) {
          brace = braceNext & 0xff;
        } else {
          const top = braceStack[braceStack.length - 1];
          if (top === undefined) {
            braceStack.push(255);
            brace = 255;
          } else {
            brace = top;
          }
        }
        appendText(begin, ix);
        append(ix, ix + 1, { t: "maybeMath", canOpen, canClose, brace });
        begin = ix + 1;
        ix += 1;
        continue;
      }
      if (c === "{") {
        if (braceStack.length === MAX) {
          braceStack.push(braceNext & 0xff);
          braceNext = MAX;
        } else if (braceStack.length > MAX) {
          braceNext += 1;
        } else if (braceStack.length > 0) {
          braceStack.push(braceNext & 0xff);
          braceNext += 1;
        }
        ix += 1;
        continue;
      }
      if (c === "}") {
        if (braceStack.length === 1) {
          braceStack[0] = ((braceStack[0] ?? 0) - 1) & 0xff;
        } else if (braceStack.length > MAX) {
          if (braceNext <= MAX) {
            braceStack.pop();
          } else {
            braceNext -= 1;
          }
        } else {
          braceStack.pop();
        }
        ix += 1;
        continue;
      }
      if (c === "`") {
        appendText(begin, ix);
        let count = 1;
        while (s[ix + count] === "`") {
          count++;
        }
        append(ix, ix + count, { t: "maybeCode", count, backslash: false });
        begin = ix + count;
        ix += count;
        continue;
      }
      if (c === "<" && s[ix + 1] !== "\\") {
        appendText(begin, ix);
        append(ix, ix + 1, { t: "maybeHtml" });
        begin = ix + 1;
        ix += 1;
        continue;
      }
      if (c === "!") {
        if (s[ix + 1] === "[") {
          appendText(begin, ix);
          append(ix, ix + 2, { t: "maybeImage" });
          begin = ix + 2;
          ix += 2;
          continue;
        }
        ix += 1;
        continue;
      }
      if (c === "[") {
        appendText(begin, ix);
        append(ix, ix + 1, { t: "maybeLinkOpen" });
        begin = ix + 1;
        ix += 1;
        continue;
      }
      if (c === "]") {
        appendText(begin, ix);
        append(ix, ix + 1, { t: "maybeLinkClose", couldBeRef: true });
        begin = ix + 1;
        ix += 1;
        continue;
      }
      if (c === "&") {
        const [n, v] = scanEntity(s, ix);
        if (v !== null) {
          appendText(begin, ix);
          append(ix, ix + n, { t: "synth" });
          begin = ix + n;
          ix += n;
          continue;
        }
        ix += 1;
        continue;
      }
      ix += 1;
    }
    appendText(begin, s.length);
  }

  private scanNodesToIx(nodeIn: number | null, ix: number): number | null {
    let node = nodeIn;
    while (node !== null) {
      const n = this.node(node);
      if (n.end <= ix) {
        node = n.next;
      } else {
        break;
      }
    }
    return node;
  }

  handleInline(first: number, parent: number): void {
    this.pass1(first, parent);
    this.emphasis(first);
  }

  private isMaybeMath(ix: number | null): boolean {
    return ix !== null && this.node(ix).body.t === "maybeMath";
  }

  private pass1(first: number, parent: number): void {
    let cur: number | null = first;
    let prev: number | null = null;
    const s = this.s;
    while (cur !== null) {
      let curIx: number = cur;
      const n = this.node(curIx);
      const body = n.body;
      if (body.t === "maybeHtml") {
        const next = n.next;
        const auto = next === null ? null : scanAutolink(s, this.node(next).start);
        if (auto !== null) {
          const [ix, uri, type] = auto;
          const node = this.scanNodesToIx(next, ix);
          const textNode = this.alloc({ start: n.start + 1, end: ix - 1, body: TEXT, next: null, child: null });
          this.links.push({ type, url: uri });
          n.body = { t: "link", link: this.links.length - 1 };
          n.end = ix;
          n.next = node;
          n.child = textNode;
          prev = cur;
          cur = node;
          if (cur !== null) {
            const c2 = this.node(cur);
            c2.start = Math.max(c2.start, ix);
          }
          continue;
        }
        const html = next === null ? null : scanInlineHtml(s, this.node(next).start, this.guard);
        if (html !== null) {
          const node = this.scanNodesToIx(next, html);
          n.body = { t: "inlineHtml" };
          n.end = html;
          n.next = node;
          prev = cur;
          cur = node;
          if (cur !== null) {
            const c2 = this.node(cur);
            c2.start = Math.max(c2.start, html);
          }
          continue;
        }
        n.body = TEXT;
      } else if (body.t === "maybeMath") {
        if (!body.canOpen) {
          n.body = TEXT;
          prev = cur;
          cur = n.next;
          continue;
        }
        const isDisplay = this.isMaybeMath(n.next);
        let scan: number | null = n.next;
        if (isDisplay && scan !== null) {
          scan = this.node(scan).next;
        }
        let invalid = false;
        while (scan !== null) {
          const sb = this.node(scan).body;
          if (sb.t === "maybeMath") {
            const delimIsDisplay = this.isMaybeMath(this.node(scan).next);
            if (!invalid && sb.brace === body.brace) {
              if ((!isDisplay && sb.canClose) || (isDisplay && delimIsDisplay)) {
                break;
              }
              invalid = true;
            }
          }
          scan = this.node(scan).next;
        }
        if (scan !== null) {
          this.makeMathSpan(curIx, scan);
        } else {
          n.body = TEXT;
        }
      } else if (body.t === "maybeCode") {
        let search = body.count;
        if (body.backslash) {
          search -= 1;
          if (search === 0) {
            n.body = TEXT;
            prev = cur;
            cur = n.next;
            continue;
          }
        }
        let scan: number | null = search > 0 ? n.next : null;
        while (scan !== null) {
          const sb = this.node(scan).body;
          if (sb.t === "maybeCode" && sb.count === search) {
            this.makeCodeSpan(curIx, scan, body.backslash);
            break;
          }
          scan = this.node(scan).next;
        }
        if (scan === null) {
          n.body = TEXT;
        }
      } else if (body.t === "maybeLinkOpen" || body.t === "maybeImage") {
        n.body = TEXT;
        const doubled = n.next !== null && this.node(n.next).body.t === "maybeLinkOpen";
        const ty: LinkStackTy = body.t === "maybeImage" ? "image" : "link";
        if (doubled) {
          this.wikiStack.push({ node: curIx, ty });
        }
        this.linkStack.push({ node: curIx, ty });
      } else if (body.t === "maybeLinkClose") {
        n.body = TEXT;
        const tos = this.linkStack.pop();
        if (n.next !== null && this.node(n.next).body.t === "maybeLinkClose") {
          const w = this.handleWikilink(curIx, prev);
          if (w !== null) {
            prev = w;
            cur = this.node(w).next;
            continue;
          }
        }
        if (tos !== undefined) {
          const pb = this.node(parent).body;
          if (tos.ty !== "image" && pb.t === "link") {
            continue;
          }
          if (tos.ty === "disabled") {
            continue;
          }
          const next = n.next;
          const inline = scanInlineLink(s, n.end);
          if (inline !== null) {
            const [nextIx, url] = inline;
            const nextNode = this.scanNodesToIx(next, nextIx);
            if (prev !== null) {
              this.node(prev).next = null;
            }
            cur = tos.node;
            curIx = tos.node;
            const tn = this.node(curIx);
            this.links.push({ type: { t: "inline" }, url });
            tn.body = tos.ty === "image" ? { t: "image", link: this.links.length - 1 } : { t: "link", link: this.links.length - 1 };
            tn.child = tn.next;
            tn.next = nextNode;
            tn.end = nextIx;
            if (nextNode !== null) {
              const nn = this.node(nextNode);
              nn.start = Math.max(nn.start, nextIx);
            }
            if (tos.ty === "link") {
              this.linkStack.disableAll();
              this.wikiStack.disableAll();
            }
          }
        }
      }
      prev = cur;
      cur = this.node(curIx).next;
    }
    this.linkStack.clear();
    this.wikiStack.clear();
  }

  private handleWikilink(curIx: number, prev: number | null): number | null {
    const n = this.node(curIx);
    const nextIx = n.next;
    if (nextIx === null) {
      return null;
    }
    const tos = this.wikiStack.pop();
    if (tos === undefined || tos.ty === "disabled") {
      return null;
    }
    const after = this.node(tos.node).next;
    const bodyNode0 = after === null ? null : this.node(after).next;
    if (bodyNode0 === null) {
      return null;
    }
    const startIx = this.node(bodyNode0).start;
    const endIx = n.start;
    if (endIx <= startIx) {
      return null;
    }
    let hasPothole: boolean;
    let bodyNode: number;
    let wikitext: string;
    const pipe = this.s.slice(startIx, endIx).indexOf("|");
    if (pipe >= 0) {
      const rest = startIx + pipe + 1;
      wikitext = this.s.slice(startIx, startIx + pipe);
      if (wikitext === "") {
        return null;
      }
      if (rest >= endIx) {
        bodyNode = this.alloc({ start: rest, end: rest, body: TEXT, next: null, child: null });
      } else {
        const b = this.scanNodesToIx(bodyNode0, rest);
        if (b === null) {
          return null;
        }
        this.node(b).start = rest;
        bodyNode = b;
      }
      hasPothole = true;
    } else {
      wikitext = this.s.slice(startIx, endIx);
      if (wikitext === "") {
        return null;
      }
      bodyNode = this.alloc({ start: startIx, end: endIx, body: TEXT, next: null, child: null });
      hasPothole = false;
    }
    this.links.push({ type: { t: "wiki", hasPothole }, url: wikitext });
    if (prev !== null) {
      this.node(prev).next = null;
    }
    const tn = this.node(tos.node);
    tn.body = tos.ty === "image" ? { t: "image", link: this.links.length - 1 } : { t: "link", link: this.links.length - 1 };
    tn.child = bodyNode;
    tn.next = this.node(nextIx).next;
    tn.end = endIx + 2;
    this.linkStack.disableAll();
    this.wikiStack.disableAll();
    this.wikiStack.clear();
    return tos.node;
  }

  private makeMathSpan(open: number, closeIn: number): void {
    let close = closeIn;
    const on = this.node(open);
    const startIsDisplay = on.next !== null && on.next !== close && this.isMaybeMath(on.next);
    const endIsDisplay = this.isMaybeMath(this.node(close).next);
    const isDisplay = startIsDisplay && endIsDisplay;
    if (isDisplay) {
      close = this.node(close).next ?? close;
      on.next = close;
      on.end += 1;
      this.node(close).start -= 1;
    } else {
      if (on.end === this.node(close).start) {
        on.body = TEXT;
        return;
      }
      on.next = close;
    }
    const cn = this.node(close);
    on.body = { t: "math", display: isDisplay };
    on.end = cn.end;
    on.next = cn.next;
  }

  private makeCodeSpan(open: number, close: number, backslash: boolean): void {
    const on = this.node(open);
    const cn = this.node(close);
    if (backslash) {
      on.body = TEXT;
      on.end = on.start + 1;
      on.next = close;
      cn.body = { t: "code" };
      cn.start = on.start + 1;
    } else {
      on.body = { t: "code" };
      on.end = cn.end;
      on.next = cn.next;
    }
  }

  private lowerbound(c: string, count: number, both: boolean): number {
    const lb = this.lowerBounds;
    if (c === "_") {
      const m = lb[6 + (count % 3)] ?? 0;
      return both ? m : Math.min(m, lb[0] ?? 0);
    }
    if (c === "*") {
      const m = lb[2 + (count % 3)] ?? 0;
      return both ? m : Math.min(m, lb[1] ?? 0);
    }
    return lb[5] ?? 0;
  }

  private setLowerbound(c: string, count: number, both: boolean, v: number): void {
    if (c === "_") {
      this.lowerBounds[6 + (count % 3)] = v;
      if (!both) {
        this.lowerBounds[0] = v;
      }
    } else if (c === "*") {
      this.lowerBounds[2 + (count % 3)] = v;
      if (!both) {
        this.lowerBounds[1] = v;
      }
    } else {
      this.lowerBounds[5] = v;
    }
  }

  private findMatch(c: string, runLength: number, both: boolean): InlineEl | null {
    const lower = Math.min(this.inlineStack.length, this.lowerbound(c, runLength, both));
    let found = -1;
    for (let i = this.inlineStack.length - 1; i >= lower; i--) {
      const el = this.inlineStack[i];
      if (el === undefined) {
        continue;
      }
      if (c === "~" && runLength !== el.runLength) {
        continue;
      }
      if (el.c === c && ((!both && !el.both) || (runLength + el.runLength) % 3 !== 0 || runLength % 3 === 0)) {
        found = i;
        break;
      }
    }
    if (found >= 0) {
      const match = this.inlineStack[found];
      for (const el of this.inlineStack.slice(found + 1)) {
        for (let i = 0; i < el.count; i++) {
          this.node(el.start + i).body = TEXT;
        }
      }
      this.inlineStack.length = found;
      for (let k = 0; k < this.lowerBounds.length; k++) {
        if ((this.lowerBounds[k] ?? 0) > found) {
          this.lowerBounds[k] = found;
        }
      }
      return match ?? null;
    }
    this.setLowerbound(c, runLength, both, this.inlineStack.length);
    return null;
  }

  private emphasis(first: number): void {
    let prev: number | null = null;
    let cur: number | null = first;
    while (cur !== null) {
      let curIx: number = cur;
      const body = this.node(curIx).body;
      if (body.t === "maybeEmphasis") {
        let count = body.count;
        const runLength = count;
        const c = this.s[this.node(curIx).start] ?? "";
        const both = body.canOpen && body.canClose;
        if (body.canClose) {
          for (;;) {
            const el = this.findMatch(c, runLength, both);
            if (el === null) {
              break;
            }
            if (prev !== null) {
              this.node(prev).next = null;
            }
            const matchCount = Math.min(count, el.count);
            let end = curIx - 1;
            let start = el.start + el.count;
            while (start > el.start + el.count - matchCount) {
              const inc = start > el.start + el.count - matchCount + 1 ? 2 : 1;
              let ty: Body;
              if (c === "~") {
                ty = { t: "strikethrough" };
              } else if (inc === 2) {
                ty = { t: "strong" };
              } else {
                ty = { t: "emphasis" };
              }
              const root = start - inc;
              end = end + inc;
              const rn = this.node(root);
              rn.body = ty;
              rn.end = this.node(end).end;
              rn.child = start;
              rn.next = null;
              start = root;
            }
            const prevIx = el.start + el.count - matchCount;
            prev = prevIx;
            cur = this.node(curIx + matchCount - 1).next;
            this.node(prevIx).next = cur;
            if (el.count > matchCount) {
              this.inlineStack.push({ start: el.start, count: el.count - matchCount, runLength: el.runLength, c: el.c, both: el.both });
            }
            count -= matchCount;
            if (count > 0 && cur !== null) {
              curIx = cur;
            } else {
              break;
            }
          }
        }
        if (count > 0) {
          if (body.canOpen) {
            this.inlineStack.push({ start: curIx, runLength, count, c, both });
          } else {
            for (let i = 0; i < count; i++) {
              this.node(curIx + i).body = TEXT;
            }
          }
          const prevIx = curIx + count - 1;
          prev = prevIx;
          cur = this.node(prevIx).next;
        }
        continue;
      }
      prev = cur;
      cur = this.node(curIx).next;
    }
    for (const el of this.inlineStack) {
      for (let i = 0; i < el.count; i++) {
        this.node(el.start + i).body = TEXT;
      }
    }
    this.inlineStack = [];
    this.lowerBounds = [0, 0, 0, 0, 0, 0, 0, 0, 0];
  }

  events(): InlineEvent[] {
    const out: InlineEvent[] = [];
    this.walk(this.node(this.root).child, this.root, out);
    return out;
  }

  private isMaybeInline(b: Body): boolean {
    return (
      b.t === "maybeEmphasis" ||
      b.t === "maybeMath" ||
      b.t === "maybeCode" ||
      b.t === "maybeHtml" ||
      b.t === "maybeLinkOpen" ||
      b.t === "maybeLinkClose" ||
      b.t === "maybeImage"
    );
  }

  private walk(firstIn: number | null, parent: number, out: InlineEvent[]): void {
    let cur = firstIn;
    while (cur !== null) {
      if (this.isMaybeInline(this.node(cur).body)) {
        this.handleInline(cur, parent);
      }
      const n = this.node(cur);
      const b = n.body;
      const range = { start: n.start, end: n.end };
      if (b.t === "strong" || b.t === "emphasis" || b.t === "strikethrough") {
        out.push({ t: "start", tag: b.t, ...range });
        this.walk(n.child, cur, out);
        out.push({ t: "end", tag: b.t, ...range });
      } else if (b.t === "link" || b.t === "image") {
        const def = this.links[b.link] ?? { type: { t: "inline" }, url: "" };
        out.push({ t: "startLink", image: b.t === "image", type: def.type, url: def.url, ...range });
        this.walk(n.child, cur, out);
        out.push({ t: "endLink", image: b.t === "image", ...range });
      } else if (b.t === "code") {
        out.push({ t: "code", ...range });
      } else if (b.t === "math") {
        out.push({ t: "math", display: b.display, ...range });
      } else if (b.t === "inlineHtml") {
        out.push({ t: "html", ...range });
      } else if (b.t === "hardBreak") {
        out.push({ t: "break", ...range });
      } else {
        out.push({ t: "text", ...range });
      }
      cur = n.next;
    }
  }
}

export function inlineEvents(text: string): InlineEvent[] {
  return new Parser(text).events();
}
