import { Doc, NUL, isBlank, pos, samePos, type Pos } from "./doc";

export type MotionKind = "exclusive" | "inclusive" | "linewise";

export function fwdWord(doc: Doc, cur: Pos, countIn: number, big: boolean, eol: boolean): boolean {
  let count = countIn;
  while (--count >= 0) {
    const sclass = doc.cls(cur, big);
    const lastLine = cur.line === doc.lastLine();
    let i = doc.inc(cur);
    if (i === -1 || (i >= 1 && lastLine)) {
      return false;
    }
    if (i >= 1 && eol && count === 0) {
      return true;
    }
    if (sclass !== 0) {
      while (doc.cls(cur, big) === sclass) {
        i = doc.inc(cur);
        if (i === -1 || (i >= 1 && eol && count === 0)) {
          return true;
        }
      }
    }
    while (doc.cls(cur, big) === 0) {
      if (cur.col === 0 && doc.isEmptyLine(cur.line)) {
        break;
      }
      i = doc.inc(cur);
      if (i === -1 || (i >= 1 && eol && count === 0)) {
        return true;
      }
    }
  }
  return true;
}

function skipChars(doc: Doc, cur: Pos, cls: number, big: boolean, forward: boolean): boolean {
  while (doc.cls(cur, big) === cls) {
    const r = forward ? doc.inc(cur) : doc.dec(cur);
    if (r === -1) {
      return true;
    }
  }
  return false;
}

export function bckWord(doc: Doc, cur: Pos, count: number, big: boolean, stopIn: boolean): boolean {
  let stop = stopIn;
  for (let k = 0; k < count; k++) {
    const sclass = doc.cls(cur, big);
    if (doc.dec(cur) === -1) {
      return false;
    }
    let finished = false;
    if (!stop || sclass === doc.cls(cur, big) || sclass === 0) {
      while (doc.cls(cur, big) === 0) {
        if (cur.col === 0 && doc.isEmptyLine(cur.line)) {
          finished = true;
          break;
        }
        if (doc.dec(cur) === -1) {
          return true;
        }
      }
      if (!finished && skipChars(doc, cur, doc.cls(cur, big), big, false)) {
        return true;
      }
    }
    if (!finished) {
      doc.inc(cur);
    }
    stop = false;
  }
  return true;
}

export function endWord(doc: Doc, cur: Pos, count: number, big: boolean, stopIn: boolean, empty: boolean): boolean {
  let stop = stopIn;
  for (let k = 0; k < count; k++) {
    const sclass = doc.cls(cur, big);
    if (doc.inc(cur) === -1) {
      return false;
    }
    let finished = false;
    if (doc.cls(cur, big) === sclass && sclass !== 0) {
      if (skipChars(doc, cur, sclass, big, true)) {
        return false;
      }
    } else if (!stop || sclass === 0) {
      while (doc.cls(cur, big) === 0) {
        if (empty && cur.col === 0 && doc.isEmptyLine(cur.line)) {
          finished = true;
          break;
        }
        if (doc.inc(cur) === -1) {
          return false;
        }
      }
      if (!finished && skipChars(doc, cur, doc.cls(cur, big), big, true)) {
        return false;
      }
    }
    if (!finished) {
      doc.dec(cur);
    }
    stop = false;
  }
  return true;
}

export function bckendWord(doc: Doc, cur: Pos, count: number, big: boolean, eol: boolean): boolean {
  for (let k = 0; k < count; k++) {
    const sclass = doc.cls(cur, big);
    let i = doc.dec(cur);
    if (i === -1) {
      return false;
    }
    if (eol && i === 1) {
      return true;
    }
    if (sclass !== 0) {
      while (doc.cls(cur, big) === sclass) {
        i = doc.dec(cur);
        if (i === -1 || (eol && i === 1)) {
          return true;
        }
      }
    }
    while (doc.cls(cur, big) === 0) {
      if (cur.col === 0 && doc.isEmptyLine(cur.line)) {
        break;
      }
      i = doc.dec(cur);
      if (i === -1 || (eol && i === 1)) {
        return true;
      }
    }
  }
  return true;
}

function inMacro(opt: string, s0: string, s1: string): boolean {
  const m = Array.from(opt);
  for (let i = 0; i < m.length; i += 2) {
    const m0 = m[i] ?? NUL;
    const m1 = m[i + 1] ?? NUL;
    if (
      (m0 === s0 || (m0 === " " && (s0 === NUL || s0 === " "))) &&
      (m1 === s1 || ((m1 === NUL || m1 === " ") && (s0 === NUL || s1 === NUL || s1 === " ")))
    ) {
      return true;
    }
  }
  return false;
}

export function startPs(doc: Doc, line: number, para: string, both: boolean): boolean {
  const first = doc.ch(pos(line, 0));
  if (first === para || first === "\x0c" || (both && first === "}")) {
    return true;
  }
  if (first === ".") {
    const a = doc.ch(pos(line, 1));
    const b = a === NUL ? NUL : doc.ch(pos(line, 2));
    const sections = "SHNHH HUnhsh";
    const paragraphs = "IPLPPPQPP TPHPLIPpLpItpplpipbp";
    if (inMacro(sections, a, b) || (para === NUL && inMacro(paragraphs, a, b))) {
      return true;
    }
  }
  return false;
}

export function findpar(
  doc: Doc,
  cur: Pos,
  forward: boolean,
  countIn: number,
  what: string,
  both: boolean,
): [Pos, boolean] | null {
  let curr = cur.line;
  const last = doc.lastLine();
  const dir = forward ? 1 : -1;
  let count = countIn;
  while (--count >= 0) {
    let didSkip = false;
    let first = true;
    for (;;) {
      if (!doc.isEmptyLine(curr)) {
        didSkip = true;
      }
      if (!first && didSkip && startPs(doc, curr, what, both)) {
        break;
      }
      curr += dir;
      if (curr < 0 || curr > last) {
        if (count > 0) {
          return null;
        }
        curr -= dir;
        break;
      }
      first = false;
    }
  }
  if (both && doc.ch(pos(curr, 0)) === "}") {
    curr += 1;
  }
  if (curr === doc.lastLine() && what !== "}" && forward) {
    const len = doc.len(curr);
    if (len !== 0) {
      return [pos(curr, len - 1), true];
    }
    return [pos(curr, 0), false];
  }
  return [pos(curr, 0), false];
}

function has(set: string, c: string): boolean {
  return c !== NUL && c !== "" && set.includes(c);
}

export function findsent(doc: Doc, start: Pos, forward: boolean, countIn: number): Pos | null {
  let p: Pos = { ...start };
  const step = (q: Pos): number => (forward ? doc.incl(q) : doc.decl(q));
  let count = countIn;
  while (--count >= 0) {
    const prev = { ...p };
    let noskip = false;
    let gotoFound = false;
    if (doc.ch(p) === NUL) {
      for (;;) {
        if (step(p) === -1) {
          break;
        }
        if (doc.ch(p) !== NUL) {
          break;
        }
      }
      if (forward) {
        gotoFound = true;
      }
    } else if (forward && p.col === 0 && startPs(doc, p.line, NUL, false)) {
      if (p.line === doc.lastLine()) {
        return null;
      }
      p.line += 1;
      gotoFound = true;
    } else if (!forward) {
      doc.decl(p);
    }

    if (!gotoFound) {
      let foundDot = false;
      for (;;) {
        const c = doc.ch(p);
        if (!(isBlank(c) || has(".!?)]\"'", c))) {
          break;
        }
        const tpos = { ...p };
        if (doc.decl(tpos) === -1 || (doc.isEmptyLine(tpos.line) && forward)) {
          break;
        }
        if (foundDot) {
          break;
        }
        if (has(".!?", c)) {
          foundDot = true;
        }
        const tc = doc.ch(tpos);
        if (has(")]\"'", c) && !has(".!?)]\"'", tc)) {
          break;
        }
        doc.decl(p);
      }
      const startlnum = p.line;
      for (;;) {
        const c = doc.ch(p);
        if (c === NUL || (p.col === 0 && startPs(doc, p.line, NUL, false))) {
          if (!forward && p.line !== startlnum) {
            p.line += 1;
            p.col = 0;
          }
          break;
        }
        if (c === "." || c === "!" || c === "?") {
          const tpos = { ...p };
          let r: number;
          for (;;) {
            r = doc.inc(tpos);
            if (r === -1) {
              break;
            }
            const c2 = doc.ch(tpos);
            if (!has(")]\"'", c2)) {
              break;
            }
          }
          const c2 = doc.ch(tpos);
          if (r === -1 || c2 === " " || c2 === "\t" || c2 === NUL) {
            p = tpos;
            if (doc.ch(p) === NUL) {
              doc.inc(p);
            }
            break;
          }
        }
        if (step(p) === -1) {
          if (count > 0) {
            return null;
          }
          noskip = true;
          break;
        }
      }
    }
    if (!noskip) {
      while (doc.ch(p) === " " || doc.ch(p) === "\t") {
        if (doc.incl(p) === -1) {
          break;
        }
      }
    }
    if (samePos(prev, p)) {
      if (step(p) === -1) {
        if (count > 0) {
          return null;
        }
        break;
      }
      count += 1;
    }
  }
  return p;
}

export function findChar(
  doc: Doc,
  cur: Pos,
  c: string,
  forward: boolean,
  till: boolean,
  countIn: number,
  repeat: boolean,
): Pos | null {
  const line = doc.lineChars(cur.line);
  let col = cur.col;
  let count = countIn;
  let first = true;
  while (count > 0) {
    for (;;) {
      col += forward ? 1 : -1;
      if (col < 0 || col >= line.length) {
        return null;
      }
      if (line[col] === c) {
        if (till && repeat && first && count === 1 && Math.abs(col - cur.col) === 1) {
          continue;
        }
        break;
      }
    }
    first = false;
    count -= 1;
  }
  if (till) {
    col += forward ? -1 : 1;
  }
  return pos(cur.line, col);
}

const PAIRS: ReadonlyArray<readonly [string, string]> = [
  ["(", ")"],
  ["[", "]"],
  ["{", "}"],
];

export function inQuotes(line: string[], col: number): boolean | null {
  let total = 0;
  let before = 0;
  let i = 0;
  while (i < line.length) {
    if (line[i] === "\\") {
      i += 2;
      continue;
    }
    if (line[i] === '"') {
      total += 1;
      if (i < col) {
        before += 1;
      }
    }
    i += 1;
  }
  return total % 2 === 1 ? null : before % 2 === 1;
}

export function matchPair(doc: Doc, cur: Pos): Pos | null {
  const line = doc.lineChars(cur.line);
  let col = cur.col;
  let open = "";
  let close = "";
  let on = "";
  for (;;) {
    const c = line[col];
    if (c === undefined) {
      return null;
    }
    const pair = PAIRS.find(([o, cl]) => o === c || cl === c);
    if (pair !== undefined) {
      open = pair[0];
      close = pair[1];
      on = c;
      break;
    }
    col += 1;
  }
  const start = pos(cur.line, col);
  const forward = on === open;
  const startInQuotes = inQuotes(line, col) === true;
  return findUnmatched(doc, start, forward ? close : open, forward ? open : close, forward, !startInQuotes);
}

export function findUnmatched(
  doc: Doc,
  start: Pos,
  find: string,
  other: string,
  forward: boolean,
  skipQuoted: boolean,
): Pos | null {
  if (!skipQuoted) {
    return findUnmatchedFast(doc, start, find, other, forward);
  }
  let line = start.line;
  let cs = doc.lineChars(line);
  let col = start.col;
  let depth = 0;
  const last = doc.lastLine();
  for (;;) {
    if (forward) {
      col += 1;
      while (col >= cs.length) {
        if (line === last) {
          return null;
        }
        line += 1;
        cs = doc.lineChars(line);
        col = 0;
        if (cs.length > 0) {
          break;
        }
      }
    } else {
      col -= 1;
      while (col < 0) {
        if (line === 0) {
          return null;
        }
        line -= 1;
        cs = doc.lineChars(line);
        col = cs.length - 1;
      }
    }
    const c = cs[col] ?? "";
    if (c !== find && c !== other) {
      continue;
    }
    if (skipQuoted && inQuotes(cs, col) === true) {
      continue;
    }
    let backslashes = 0;
    for (let k = col - 1; k >= 0 && cs[k] === "\\"; k--) {
      backslashes++;
    }
    if (backslashes % 2 === 1) {
      continue;
    }
    if (c === other) {
      depth += 1;
    } else if (depth === 0) {
      return pos(line, col);
    } else {
      depth -= 1;
    }
  }
}

function findUnmatchedFast(doc: Doc, start: Pos, find: string, other: string, forward: boolean): Pos | null {
  const rope = doc.rope;
  const text = rope.toString();
  const at = doc.offset(start);
  const escaped = (unit: number): boolean => {
    let n = 0;
    for (let k = unit - 1; k >= 0 && text[k] === "\\"; k--) {
      n++;
    }
    return n % 2 === 1;
  };
  let depth = 0;
  const hit = (unit: number): boolean => {
    const b = text[unit];
    if ((b !== find && b !== other) || escaped(unit)) {
      return false;
    }
    if (b === other) {
      depth += 1;
      return false;
    }
    if (depth === 0) {
      return true;
    }
    depth -= 1;
    return false;
  };
  if (forward) {
    const from = rope.unit(Math.min(at + 1, rope.lenChars()));
    for (let k = from; k < text.length; k++) {
      if (hit(k)) {
        return doc.pos(rope.charOfUnit(k));
      }
    }
  } else {
    const to = rope.unit(Math.min(at, rope.lenChars()));
    for (let k = to - 1; k >= 0; k--) {
      if (hit(k)) {
        return doc.pos(rope.charOfUnit(k));
      }
    }
  }
  return null;
}
