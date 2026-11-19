import { Doc, NUL, comparePos, isBlank, pos, samePos, type Pos } from "./doc";
import { bckWord, bckendWord, endWord, findUnmatched, findsent, fwdWord, startPs } from "./motion";

export type VisualIn = { anchor: Pos; linewise: boolean };

export type Selected = { start: Pos | null; cursor: Pos; inclusive: boolean; linewise: boolean };

function cp(p: Pos): Pos {
  return { line: p.line, col: p.col };
}

function lt(a: Pos, b: Pos): boolean {
  return comparePos(a, b) < 0;
}

function inindent(doc: Doc, p: Pos, extra: number): boolean {
  return doc.firstNonBlank(p.line) >= p.col + extra;
}

function oneleft(p: Pos): boolean {
  if (p.col === 0) {
    return false;
  }
  p.col -= 1;
  return true;
}

function backInLine(doc: Doc, p: Pos, big: boolean): void {
  const sclass = doc.cls(p, big);
  for (;;) {
    if (p.col === 0) {
      break;
    }
    doc.dec(p);
    if (doc.cls(p, big) !== sclass) {
      doc.inc(p);
      break;
    }
  }
}

export function currentWord(
  doc: Doc,
  cur0: Pos,
  visual: VisualIn | null,
  countIn: number,
  include: boolean,
  big: boolean,
): Selected | null {
  const cur = cp(cur0);
  let count = countIn;
  let inclusive = true;
  let includeWhite = false;
  let startPos = pos(0, 0);
  let newAnchor: Pos | null = null;
  const visActive = visual !== null;
  const anchor = visual === null ? null : visual.anchor;

  if (!visActive || (anchor !== null && samePos(anchor, cur))) {
    backInLine(doc, cur, big);
    startPos = cp(cur);
    if ((doc.cls(cur, big) === 0) === include) {
      if (!endWord(doc, cur, 1, big, true, true)) {
        return null;
      }
    } else {
      fwdWord(doc, cur, 1, big, true);
      if (cur.col === 0) {
        doc.decl(cur);
      } else {
        oneleft(cur);
      }
      if (include) {
        includeWhite = true;
      }
    }
    newAnchor = cp(startPos);
    count -= 1;
  }

  while (count > 0) {
    inclusive = true;
    if (visActive && anchor !== null && lt(cur, anchor)) {
      if (doc.decl(cur) === -1) {
        return null;
      }
      if (include !== (doc.cls(cur, big) !== 0)) {
        if (!bckWord(doc, cur, 1, big, true)) {
          return null;
        }
      } else {
        if (!bckendWord(doc, cur, 1, big, true)) {
          return null;
        }
        doc.incl(cur);
      }
    } else {
      if (doc.incl(cur) === -1) {
        return null;
      }
      if (include !== (doc.cls(cur, big) === 0)) {
        if (!fwdWord(doc, cur, 1, big, true) && count > 1) {
          return null;
        }
        if (!oneleft(cur)) {
          inclusive = false;
        }
      } else if (!endWord(doc, cur, 1, big, true, true)) {
        return null;
      }
    }
    count -= 1;
  }

  if (includeWhite && (doc.cls(cur, big) !== 0 || (cur.col === 0 && !inclusive))) {
    const p = cp(startPos);
    if (oneleft(p)) {
      backInLine(doc, p, big);
      if (doc.cls(p, big) === 0 && p.col > 0) {
        newAnchor = p;
      }
    }
  }
  return { start: newAnchor, cursor: cur, inclusive, linewise: false };
}

function findFirstBlank(doc: Doc, p: Pos): void {
  while (doc.decl(p) !== -1) {
    if (!isBlank(doc.ch(p))) {
      doc.incl(p);
      break;
    }
  }
}

function findsentForward(doc: Doc, cur: Pos, countIn: number, atStartIn: boolean): void {
  let count = countIn;
  let atStartSent = atStartIn;
  while (count > 0) {
    count -= 1;
    const p = findsent(doc, cur, true, 1);
    if (p !== null) {
      cur.line = p.line;
      cur.col = p.col;
    }
    if (atStartSent) {
      findFirstBlank(doc, cur);
    }
    if (count === 0 || atStartSent) {
      doc.decl(cur);
    }
    atStartSent = !atStartSent;
  }
}

function setPos(target: Pos, p: Pos): void {
  target.line = p.line;
  target.col = p.col;
}

export function currentSent(
  doc: Doc,
  cur0: Pos,
  visual: VisualIn | null,
  count: number,
  include: boolean,
): Selected | null {
  let startPos = cp(cur0);
  const p0 = cp(startPos);
  const cur = cp(findsent(doc, cur0, true, 1) ?? cur0);
  const anchor = visual === null ? null : visual.anchor;

  const extend = (start: Pos, posIn: Pos, a: Pos): Selected => {
    let n = count;
    const p = cp(posIn);
    if (lt(start, a)) {
      let atStartSent = true;
      doc.decl(p);
      while (lt(p, cur)) {
        if (!isBlank(doc.ch(p))) {
          atStartSent = false;
          break;
        }
        doc.incl(p);
      }
      if (!atStartSent) {
        setPos(cur, findsent(doc, start, false, 1) ?? start);
        if (samePos(cur, start)) {
          atStartSent = true;
        } else {
          setPos(cur, findsent(doc, cur, true, 1) ?? cur);
        }
      }
      if (include) {
        n *= 2;
      }
      while (n > 0) {
        n -= 1;
        if (atStartSent) {
          findFirstBlank(doc, cur);
        }
        const c = doc.ch(cur);
        if (!atStartSent || (!include && !isBlank(c))) {
          setPos(cur, findsent(doc, cur, false, 1) ?? cur);
        }
        atStartSent = !atStartSent;
      }
    } else {
      doc.incl(p);
      let atStartSent = true;
      if (!samePos(p, cur)) {
        atStartSent = false;
        while (lt(p, cur)) {
          if (!isBlank(doc.ch(p))) {
            atStartSent = true;
            break;
          }
          doc.incl(p);
        }
        if (atStartSent) {
          setPos(cur, findsent(doc, cur, false, 1) ?? cur);
        } else {
          setPos(cur, start);
        }
      }
      if (include) {
        n *= 2;
      }
      findsentForward(doc, cur, n, atStartSent);
    }
    return { start: null, cursor: cp(cur), inclusive: true, linewise: false };
  };

  if (anchor !== null && !samePos(startPos, anchor)) {
    return extend(startPos, p0, anchor);
  }

  const p = cp(p0);
  while (isBlank(doc.ch(p))) {
    doc.incl(p);
  }
  let startBlank: boolean;
  if (samePos(p, cur)) {
    startBlank = true;
    findFirstBlank(doc, startPos);
  } else {
    startBlank = false;
    setPos(cur, findsent(doc, cur, false, 1) ?? cur);
    startPos = cp(cur);
  }
  const ncount = include ? count * 2 : count - (startBlank ? 1 : 0);
  if (ncount > 0) {
    findsentForward(doc, cur, ncount, true);
  } else {
    doc.decl(cur);
  }
  if (include) {
    if (startBlank) {
      findFirstBlank(doc, cur);
      if (isBlank(doc.ch(cur))) {
        doc.decl(cur);
      }
    } else if (!isBlank(doc.ch(cur))) {
      findFirstBlank(doc, startPos);
    }
  }
  if (anchor !== null) {
    if (samePos(startPos, cur)) {
      return extend(cp(startPos), cp(startPos), anchor);
    }
    return { start: startPos, cursor: cur, inclusive: true, linewise: false };
  }
  const inclusive = doc.incl(cur) === -1;
  return { start: startPos, cursor: cur, inclusive, linewise: false };
}

export function currentPar(
  doc: Doc,
  cur: Pos,
  visual: VisualIn | null,
  count: number,
  include: boolean,
): Selected | null {
  const last = doc.lastLine();
  let startLnum = cur.line;
  const white = (l: number): boolean => doc.isWhite(l);

  const extend = (startIn: number, anchorLine: number): Selected | null => {
    let s = startIn;
    const backward = s < anchorLine;
    const limit = backward ? 0 : last;
    let ok = true;
    for (let k = 0; k < count; k++) {
      if (s === limit) {
        ok = false;
        break;
      }
      let prevStartIsWhite: boolean | null = null;
      for (let t = 0; t < 2; t++) {
        s = backward ? s - 1 : s + 1;
        const startIsWhite = white(s);
        if (prevStartIsWhite === startIsWhite) {
          s = backward ? s + 1 : s - 1;
          break;
        }
        for (;;) {
          if (s === limit) {
            break;
          }
          const next = backward ? s - 1 : s + 1;
          if (startIsWhite !== white(next) || (!startIsWhite && startPs(doc, backward ? s : s + 1, NUL, false))) {
            break;
          }
          s = next;
        }
        if (!include || s === limit) {
          break;
        }
        prevStartIsWhite = startIsWhite;
      }
    }
    return ok ? { start: null, cursor: pos(s, 0), inclusive: true, linewise: true } : null;
  };

  if (visual !== null && startLnum !== visual.anchor.line) {
    return extend(startLnum, visual.anchor.line);
  }

  const whiteInFront = white(startLnum);
  while (startLnum > 0) {
    if (whiteInFront) {
      if (!white(startLnum - 1)) {
        break;
      }
    } else if (white(startLnum - 1) || startPs(doc, startLnum, NUL, false)) {
      break;
    }
    startLnum -= 1;
  }
  let endLnum = startLnum;
  while (endLnum <= last && white(endLnum)) {
    endLnum += 1;
  }
  let end = endLnum - 1;
  let i = count;
  if (!include && whiteInFront) {
    i -= 1;
  }
  const w = (l: number): boolean => l >= 0 && l <= last && white(l);
  while (i > 0) {
    i -= 1;
    if (end === last) {
      return null;
    }
    let doWhite = false;
    if (!include) {
      doWhite = w(end + 1);
    }
    if (include || !doWhite) {
      end += 1;
      while (end < last && !w(end + 1) && !startPs(doc, end + 1, NUL, false)) {
        end += 1;
      }
    }
    if (i === 0 && whiteInFront && include) {
      break;
    }
    if (include || doWhite) {
      while (end < last && w(end + 1)) {
        end += 1;
      }
    }
  }
  const finalEnd = Math.max(0, end);
  if (!whiteInFront && !white(finalEnd) && include) {
    while (startLnum > 0 && white(startLnum - 1)) {
      startLnum -= 1;
    }
  }
  if (visual !== null) {
    if (visual.linewise && startLnum === cur.line) {
      return extend(startLnum, visual.anchor.line);
    }
    const a = visual.anchor.line !== startLnum ? pos(startLnum, 0) : cp(visual.anchor);
    return { start: a, cursor: pos(finalEnd, 0), inclusive: true, linewise: true };
  }
  return { start: pos(startLnum, 0), cursor: pos(finalEnd, 0), inclusive: true, linewise: true };
}

function findNextQuote(line: string[], colIn: number, quote: string, escape: boolean): number | null {
  let col = colIn;
  for (;;) {
    const c = line[col];
    if (c === undefined) {
      return null;
    }
    if (escape && c === "\\") {
      col += 1;
      if (col >= line.length) {
        return null;
      }
    } else if (c === quote) {
      return col;
    }
    col += 1;
  }
}

function findPrevQuote(line: string[], colIn: number, quote: string, escape: boolean): number {
  let col = colIn;
  while (col > 0) {
    col -= 1;
    let n = 0;
    if (escape) {
      while (col > n && line[col - n - 1] === "\\") {
        n += 1;
      }
    }
    if (n % 2 === 1) {
      col -= n;
    } else if (line[col] === quote) {
      break;
    }
  }
  return col;
}

export function currentQuote(
  doc: Doc,
  cur: Pos,
  visual: VisualIn | null,
  count: number,
  include: boolean,
  quote: string,
): Selected | null {
  const line = doc.lineChars(cur.line);
  const at = (i: number): string => (i < 0 ? NUL : (line[i] ?? NUL));
  let colStart = cur.col;
  let colEnd = 0;
  let visEmpty = true;
  let visBefCurs = false;
  let insideQuotes = false;
  let selectedQuote = false;
  const visAnchor = visual === null ? null : visual.anchor;
  if (visAnchor !== null) {
    if (visAnchor.line !== cur.line) {
      return null;
    }
    visBefCurs = lt(visAnchor, cur);
    visEmpty = samePos(visAnchor, cur);
  }
  if (!visEmpty && visAnchor !== null) {
    const a = visAnchor;
    let i: number;
    if (visBefCurs) {
      insideQuotes = a.col > 0 && at(a.col - 1) === quote && at(cur.col) !== NUL && at(cur.col + 1) === quote;
      i = a.col;
      colEnd = cur.col;
    } else {
      insideQuotes = cur.col > 0 && at(cur.col - 1) === quote && at(a.col) !== NUL && at(a.col + 1) === quote;
      i = cur.col;
      colEnd = a.col;
    }
    while (i <= colEnd) {
      if (at(i) === NUL) {
        break;
      }
      i += 1;
      if (at(i - 1) === quote) {
        selectedQuote = true;
        break;
      }
    }
  }
  if (!visEmpty && at(colStart) === quote) {
    if (visBefCurs) {
      const s = findNextQuote(line, colStart + 1, quote, false);
      if (s === null) {
        return null;
      }
      colStart = s;
      const e = findNextQuote(line, colStart + 1, quote, true);
      if (e !== null) {
        colEnd = e;
      } else {
        colEnd = colStart;
        colStart = cur.col;
      }
    } else {
      colEnd = findPrevQuote(line, colStart, quote, false);
      if (at(colEnd) !== quote) {
        return null;
      }
      colStart = findPrevQuote(line, colEnd, quote, true);
      if (at(colStart) !== quote) {
        colStart = colEnd;
        colEnd = cur.col;
      }
    }
  } else if (at(colStart) === quote || !visEmpty) {
    let firstCol = colStart;
    if (!visEmpty) {
      if (visBefCurs) {
        const f = findNextQuote(line, colStart, quote, false);
        if (f === null) {
          return null;
        }
        firstCol = f;
      } else {
        firstCol = findPrevQuote(line, colStart, quote, false);
      }
    }
    colStart = 0;
    for (;;) {
      const s = findNextQuote(line, colStart, quote, false);
      if (s === null) {
        return null;
      }
      colStart = s;
      if (colStart > firstCol) {
        return null;
      }
      const e = findNextQuote(line, colStart + 1, quote, true);
      if (e === null) {
        return null;
      }
      colEnd = e;
      if (colStart <= firstCol && firstCol <= colEnd) {
        break;
      }
      colStart = colEnd + 1;
    }
  } else {
    colStart = findPrevQuote(line, colStart, quote, true);
    if (at(colStart) !== quote) {
      const s = findNextQuote(line, colStart, quote, false);
      if (s === null) {
        return null;
      }
      colStart = s;
    }
    const e = findNextQuote(line, colStart + 1, quote, true);
    if (e === null) {
      return null;
    }
    colEnd = e;
  }
  if (include) {
    if (isBlank(at(colEnd + 1))) {
      while (isBlank(at(colEnd + 1))) {
        colEnd += 1;
      }
    } else {
      while (colStart > 0 && isBlank(at(colStart - 1))) {
        colStart -= 1;
      }
    }
  }
  if (!include && count < 2 && (visEmpty || !insideQuotes)) {
    colStart += 1;
  }
  const start = pos(cur.line, colStart);
  let newAnchor: Pos | null = null;
  if (
    visAnchor !== null &&
    (visEmpty ||
      (visBefCurs &&
        !selectedQuote &&
        (insideQuotes || (at(visAnchor.col) !== quote && (visAnchor.col === 0 || at(visAnchor.col - 1) !== quote)))))
  ) {
    newAnchor = cp(start);
  }
  const end = pos(cur.line, colEnd);
  let inclusive = false;
  if ((include || count > 1 || (!visEmpty && insideQuotes)) && doc.inc(end) === 2) {
    inclusive = true;
  }
  if (visAnchor !== null) {
    if (visEmpty || visBefCurs) {
      doc.dec(end);
      return { start: newAnchor, cursor: end, inclusive: true, linewise: false };
    }
    let anchor: Pos | null = null;
    if (
      insideQuotes ||
      (!selectedQuote && at(visAnchor.col) !== quote && (at(visAnchor.col) === NUL || at(visAnchor.col + 1) !== quote))
    ) {
      doc.dec(end);
      anchor = cp(end);
    }
    return { start: anchor, cursor: start, inclusive: true, linewise: false };
  }
  return { start, cursor: end, inclusive, linewise: false };
}

export function currentBlock(
  doc: Doc,
  cur0: Pos,
  visual: VisualIn | null,
  count: number,
  include: boolean,
  what: string,
  other: string,
): Selected | null {
  let cur = cp(cur0);
  let oldStart = cp(cur);
  let oldEnd = cp(cur);
  const visAnchor = visual === null ? null : visual.anchor;
  if (visAnchor === null || samePos(visAnchor, cur)) {
    if (what === "{") {
      while (inindent(doc, cur, 1)) {
        if (doc.inc(cur) !== 0) {
          break;
        }
      }
    }
    if (doc.ch(cur) === what) {
      cur.col += 1;
    }
  } else if (lt(visAnchor, cur)) {
    oldStart = cp(visAnchor);
    cur = cp(visAnchor);
  } else {
    oldEnd = cp(visAnchor);
  }
  let startPos: Pos | null = null;
  const back = (p: Pos): Pos | null => findUnmatched(doc, p, what, other, false, false);
  const first = back(cur);
  if (first !== null) {
    cur = first;
    startPos = cp(first);
    for (let k = 1; k < count; k++) {
      const p = back(cur);
      if (p === null) {
        break;
      }
      cur = p;
      startPos = cp(p);
    }
  } else {
    for (let k = 0; k < count; k++) {
      const p = findUnmatched(doc, cur, what, other, true, false);
      if (p === null) {
        break;
      }
      cur = p;
      startPos = cp(p);
    }
  }
  if (startPos === null) {
    return null;
  }
  let sp: Pos = startPos;
  const fwd = (p: Pos): Pos | null => findUnmatched(doc, p, other, what, true, false);
  let endPos = fwd(cur);
  if (endPos === null) {
    return null;
  }
  cur = cp(endPos);
  let sol = false;
  if (!include) {
    for (;;) {
      doc.incl(sp);
      sol = cur.col === 0;
      doc.decl(cur);
      while (inindent(doc, cur, 1)) {
        sol = true;
        if (doc.decl(cur) !== 0) {
          break;
        }
      }
      if (samePos(sp, endPos) && visAnchor !== null) {
        return null;
      }
      if (visAnchor !== null && comparePos(sp, oldStart) >= 0 && comparePos(oldEnd, cur) >= 0 && !samePos(sp, cur)) {
        cur = cp(oldStart);
        doc.decl(cur);
        const p = back(cur);
        if (p === null) {
          return null;
        }
        sp = cp(p);
        cur = cp(p);
        endPos = fwd(cur);
        if (endPos === null) {
          return null;
        }
        cur = cp(endPos);
      } else {
        break;
      }
    }
  }
  if (visAnchor !== null) {
    if (sol && doc.ch(cur) !== NUL) {
      doc.inc(cur);
    }
    return { start: sp, cursor: cur, inclusive: true, linewise: false };
  }
  let inclusive = false;
  if (sol) {
    doc.incl(cur);
  } else if (comparePos(sp, cur) <= 0) {
    inclusive = true;
  } else {
    cur = cp(sp);
  }
  return { start: sp, cursor: cur, inclusive, linewise: false };
}

export function tagBlock(doc: Doc, cur: Pos, count: number, include: boolean): Selected | null {
  const text = Array.from(doc.rope.toString());
  const at = doc.offset(cur);
  const tags: Array<[number, number, string, boolean]> = [];
  let i = 0;
  const nameChar = /^[\p{L}\p{N}\-_:.]$/u;
  while (i < text.length) {
    if (text[i] === "<") {
      const closing = text[i + 1] === "/";
      const nameFrom = i + 1 + (closing ? 1 : 0);
      let k = nameFrom;
      while (k < text.length && nameChar.test(text[k] ?? "")) {
        k += 1;
      }
      if (k > nameFrom) {
        let close = -1;
        for (let j = k; j < text.length; j++) {
          if (text[j] === ">" || text[j] === "<") {
            close = j;
            break;
          }
        }
        if (close >= 0 && text[close] === ">") {
          const name = text.slice(nameFrom, k).join("");
          if (text[close - 1] !== "/") {
            tags.push([i, close + 1, name, closing]);
          }
          i = close + 1;
          continue;
        }
      }
    }
    i += 1;
  }
  const stack: Array<[number, number, string]> = [];
  const pairs: Array<[number, number, number, number]> = [];
  for (const [start, end, name, closing] of tags) {
    if (!closing) {
      stack.push([start, end, name]);
    } else {
      let k = -1;
      for (let j = stack.length - 1; j >= 0; j--) {
        if (stack[j]?.[2] === name) {
          k = j;
          break;
        }
      }
      const open = stack[k];
      if (k >= 0 && open !== undefined) {
        stack.length = k;
        pairs.push([open[0], open[1], start, end]);
      }
    }
  }
  const around = pairs.filter(([os, , , ce]) => os <= at && at < ce);
  around.sort((x, y) => y[0] - x[0]);
  const hit = around[Math.max(1, count) - 1];
  if (hit === undefined) {
    return null;
  }
  const [os, oe, cs, ce] = hit;
  const a = include ? os : oe;
  const b = include ? ce : cs;
  if (b <= a) {
    return { start: doc.pos(a), cursor: doc.pos(a), inclusive: false, linewise: false };
  }
  return { start: doc.pos(a), cursor: doc.pos(b - 1), inclusive: true, linewise: false };
}

type Span = [number, number, number, number];

function spansOnLine(line: string[], col: number, find: (l: string[]) => Span[]): Span | null {
  return find(line).find(([from, to]) => from <= col && col < to) ?? null;
}

function links(line: string[]): Span[] {
  const out: Span[] = [];
  let i = 0;
  while (i < line.length) {
    if (line[i] === "[" && line[i + 1] === "[") {
      let close = -1;
      for (let k = i + 2; k < Math.max(0, line.length - 1); k++) {
        if (line[k] === "]" && line[k + 1] === "]") {
          close = k;
          break;
        }
      }
      if (close >= 0) {
        let bar = -1;
        for (let k = i + 2; k < close; k++) {
          if (line[k] === "|") {
            bar = k;
            break;
          }
        }
        const innerFrom = bar >= 0 ? bar + 1 : i + 2;
        const from = i > 0 && line[i - 1] === "!" ? i - 1 : i;
        out.push([from, close + 2, innerFrom, close]);
        i = close + 2;
        continue;
      }
    } else if (line[i] === "[") {
      let close = -1;
      for (let k = i + 1; k < line.length; k++) {
        if (line[k] === "]") {
          close = k;
          break;
        }
      }
      if (close >= 0 && line[close + 1] === "(") {
        let paren = -1;
        for (let k = close + 2; k < line.length; k++) {
          if (line[k] === ")") {
            paren = k;
            break;
          }
        }
        if (paren >= 0) {
          const from = i > 0 && line[i - 1] === "!" ? i - 1 : i;
          out.push([from, paren + 1, i + 1, close]);
          i = paren + 1;
          continue;
        }
      }
    }
    i += 1;
  }
  return out;
}

function isWs(c: string | undefined): boolean {
  return c !== undefined && /^\s$/u.test(c);
}

function emphasis(line: string[]): Span[] {
  const out: Span[] = [];
  for (const marker of ["**", "__", "~~", "==", "*", "_"]) {
    const m = Array.from(marker);
    const n = m.length;
    const m0 = m[0] ?? "";
    const matches = (at: number): boolean => {
      for (let k = 0; k < n; k++) {
        if (line[at + k] !== m[k]) {
          return false;
        }
      }
      return true;
    };
    const singleOk = (at: number): boolean => n > 1 || ((at === 0 || line[at - 1] !== m0) && line[at + 1] !== m0);
    let i = 0;
    while (i + n <= line.length) {
      const after = line[i + n];
      if (matches(i) && singleOk(i) && after !== undefined && !isWs(after) && after !== m0) {
        let k = i + n;
        let found = -1;
        while (k + n <= line.length) {
          if (matches(k) && singleOk(k) && k > i + n && !isWs(line[k - 1]) && line[k + n] !== m0) {
            found = k;
            break;
          }
          k += 1;
        }
        if (found >= 0) {
          out.push([i, found + n, i + n, found]);
          i = found + n;
          continue;
        }
      }
      i += 1;
    }
  }
  return out;
}

function codeSpans(line: string[]): Span[] {
  const out: Span[] = [];
  let i = 0;
  while (i < line.length) {
    if (line[i] === "`") {
      let n = 0;
      while (line[i + n] === "`") {
        n += 1;
      }
      let k = i + n;
      let found = -1;
      while (k < line.length) {
        if (line[k] === "`") {
          let m = 0;
          while (line[k + m] === "`") {
            m += 1;
          }
          if (m === n) {
            found = k;
            break;
          }
          k += m;
        } else {
          k += 1;
        }
      }
      if (found >= 0) {
        out.push([i, found + n, i + n, found]);
        i = found + n;
        continue;
      }
      i += n;
      continue;
    }
    i += 1;
  }
  return out;
}

function charSpan(cur: Pos, span: Span, include: boolean): Selected {
  const [from, to, innerFrom, innerTo] = span;
  const a = include ? from : innerFrom;
  const b = include ? to : innerTo;
  if (b <= a) {
    return { start: pos(cur.line, a), cursor: pos(cur.line, a), inclusive: false, linewise: false };
  }
  return { start: pos(cur.line, a), cursor: pos(cur.line, b - 1), inclusive: true, linewise: false };
}

export function mdLink(doc: Doc, cur: Pos, include: boolean): Selected | null {
  const span = spansOnLine(doc.lineChars(cur.line), cur.col, links);
  return span === null ? null : charSpan(cur, span, include);
}

export function mdEmphasis(doc: Doc, cur: Pos, include: boolean): Selected | null {
  let best: Span | null = null;
  for (const s of emphasis(doc.lineChars(cur.line))) {
    if (s[0] <= cur.col && cur.col < s[1] && (best === null || s[1] - s[0] < best[1] - best[0])) {
      best = s;
    }
  }
  return best === null ? null : charSpan(cur, best, include);
}

function isFence(line: string): boolean {
  const t = line.replace(/^\s+/u, "");
  return t.startsWith("```") || t.startsWith("~~~");
}

export function mdCode(doc: Doc, cur: Pos, include: boolean): Selected | null {
  if (!isFence(doc.line(cur.line))) {
    const span = spansOnLine(doc.lineChars(cur.line), cur.col, codeSpans);
    if (span !== null) {
      return charSpan(cur, span, include);
    }
  }
  let open: number | null = null;
  for (let l = 0; l < doc.lines(); l++) {
    if (isFence(doc.line(l))) {
      if (open === null) {
        open = l;
      } else {
        if (open <= cur.line && cur.line <= l) {
          if (!include && l === 0) {
            return null;
          }
          const from = include ? open : open + 1;
          const to = include ? l : l - 1;
          if (to < from) {
            return null;
          }
          return { start: pos(from, 0), cursor: pos(to, 0), inclusive: true, linewise: true };
        }
        open = null;
      }
    }
    if (l > cur.line && open === null) {
      break;
    }
  }
  return null;
}
