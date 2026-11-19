import { charLen } from "../rope";
import type { Doc, Pos } from "./doc";

export type Pattern = { source: string; regex: RegExp };

type Magic = "very" | "normal" | "no";

const CLASS_ESCAPES: Record<string, string> = {
  s: "[ \\t]",
  S: "[^ \\t\\n]",
  d: "[0-9]",
  D: "[^0-9\\n]",
  w: "[0-9A-Za-z_]",
  W: "[^0-9A-Za-z_\\n]",
  a: "[A-Za-z]",
  A: "[^A-Za-z\\n]",
  l: "[a-z]",
  L: "[^a-z\\n]",
  u: "[A-Z]",
  U: "[^A-Z\\n]",
  x: "[0-9A-Fa-f]",
  X: "[^0-9A-Fa-f\\n]",
  h: "[A-Za-z_]",
  H: "[^A-Za-z_\\n]",
  k: "[^ \\t\\n]",
  i: "[^ \\t\\n]",
  f: "[^ \\t\\n]",
  p: "[^ \\t\\n]",
  n: "\\n",
  t: "\\t",
  e: "\\x1b",
  r: "\\r",
};

const POSIX: Record<string, string> = {
  alnum: "0-9A-Za-z",
  alpha: "A-Za-z",
  blank: " \\t",
  cntrl: "\\x00-\\x1f\\x7f",
  digit: "0-9",
  graph: "!-~",
  lower: "a-z",
  print: " -~",
  punct: "!-\\/:-@\\[-`{-~",
  space: "\\t\\n\\v\\f\\r ",
  upper: "A-Z",
  word: "0-9A-Za-z_",
  xdigit: "0-9A-Fa-f",
};

function special(c: string, escaped: boolean, magic: Magic): boolean {
  if (magic === "very") {
    return (!escaped && "()|+?={}@<>".includes(c)) || (!escaped && ".*[~^$".includes(c));
  }
  if (magic === "normal") {
    if (".*[~".includes(c)) {
      return !escaped;
    }
    return escaped && "()|+?={}<>".includes(c);
  }
  return escaped && "()|+?={}<>.*[~".includes(c);
}

function pushLiteral(c: string): string {
  return "\\.+*?()|[]{}^$#&-~".includes(c) ? `\\${c}` : c;
}

function pushClassChar(c: string): string {
  return "[&~".includes(c) ? `\\${c}` : c;
}

export function translate(pattern: string): [string, boolean | null] {
  const cs = Array.from(pattern);
  let out = "";
  let caseFlag: boolean | null = null;
  let magic: Magic = "normal";
  let i = 0;
  const n = cs.length;
  const at = (k: number): string => cs[k] ?? "";
  while (i < n) {
    const c = at(i);
    const escaped = c === "\\" && i + 1 < n;
    const atom = escaped ? at(i + 1) : c;
    const width = escaped ? 2 : 1;
    if (escaped) {
      if (atom === "c") {
        caseFlag = true;
        i += 2;
        continue;
      }
      if (atom === "C") {
        caseFlag = false;
        i += 2;
        continue;
      }
      if (atom === "v") {
        magic = "very";
        i += 2;
        continue;
      }
      if (atom === "m") {
        magic = "normal";
        i += 2;
        continue;
      }
      if (atom === "M" || atom === "V") {
        magic = "no";
        i += 2;
        continue;
      }
      const cls = CLASS_ESCAPES[atom];
      if (cls !== undefined) {
        out += cls;
        i += 2;
        continue;
      }
      if (atom === "_" && at(i + 2) === "s") {
        out += "\\s";
        i += 3;
        continue;
      }
      if (atom === "%" && at(i + 2) === "(") {
        out += "(?:";
        i += 3;
        continue;
      }
      if (atom === "z" && (at(i + 2) === "s" || at(i + 2) === "e")) {
        i += 3;
        continue;
      }
    }
    if (special(atom, escaped, magic)) {
      if (atom === "(" || atom === ")" || atom === "|" || atom === "+" || atom === "*" || atom === ".") {
        out += atom;
      } else if (atom === "?" || atom === "=") {
        out += "?";
      } else if (atom === "<" || atom === ">") {
        out += "\\b";
      } else if (atom === "~") {
        out += "";
      } else if (atom === "{") {
        let j = i + width;
        let body = "";
        while (j < n && at(j) !== "}") {
          if (at(j) !== "\\") {
            body += at(j);
          }
          j += 1;
        }
        const lazy = body.startsWith("-");
        const trimmed = body.replace(/^-+/, "");
        const quant = trimmed === "" ? "*" : trimmed.startsWith(",") ? `{0${trimmed}}` : `{${trimmed}}`;
        out += quant;
        if (lazy) {
          out += "?";
        }
        i = j + 1;
        continue;
      } else if (atom === "[") {
        let j = i + width;
        let body = "[";
        if (at(j) === "^") {
          body += "^";
          j += 1;
        }
        if (at(j) === "]") {
          body += "\\]";
          j += 1;
        }
        let closed = false;
        while (j < n) {
          const d = at(j);
          if (d === "]") {
            closed = true;
            break;
          }
          if (d === "\\" && j + 1 < n) {
            const e = at(j + 1);
            if (e === "n") {
              body += "\\n";
            } else if (e === "t") {
              body += "\\t";
            } else if (e === "e") {
              body += "\\x1b";
            } else if (e === "\\" || e === "]" || e === "^" || e === "-") {
              body += `\\${e}`;
            } else {
              body += "\\\\" + pushClassChar(e);
            }
            j += 2;
            continue;
          }
          if (d === "[" && at(j + 1) === ":") {
            let end = -1;
            for (let k = j + 2; k < Math.max(0, n - 1); k++) {
              if (at(k) === ":" && at(k + 1) === "]") {
                end = k;
                break;
              }
            }
            if (end >= 0) {
              const name = cs.slice(j + 2, end).join("");
              body += POSIX[name] ?? cs.slice(j, end + 2).join("");
              j = end + 2;
              continue;
            }
          }
          body += pushClassChar(d);
          j += 1;
        }
        if (closed) {
          body += "]";
          out += body;
          i = j + 1;
        } else {
          out += "\\[";
          i += width;
        }
        continue;
      } else if (atom === "^" || atom === "$" || atom === "@") {
        out += atom;
      } else {
        out += pushLiteral(atom);
      }
      i += width;
      continue;
    }
    if (!escaped && atom === "^" && (out === "" || out.endsWith("(") || out.endsWith("|"))) {
      out += "^";
    } else if (
      !escaped &&
      atom === "$" &&
      (i + 1 === n || (at(i + 1) === "\\" && (at(i + 2) === "|" || at(i + 2) === ")")))
    ) {
      out += "$";
    } else {
      out += pushLiteral(atom);
    }
    i += width;
  }
  return [out, caseFlag];
}

export function hasUpper(pattern: string): boolean {
  const cs = Array.from(pattern);
  for (let i = 0; i < cs.length; i++) {
    const c = cs[i] ?? "";
    if (c === "\\") {
      i++;
      continue;
    }
    if (c !== c.toLowerCase() && c === c.toUpperCase()) {
      return true;
    }
  }
  return false;
}

export function compile(pattern: string, ignorecase: boolean, smartcase: boolean, smart: boolean): Pattern | null {
  const [rx, forced] = translate(pattern);
  const ignore = forced ?? (ignorecase && !(smartcase && smart && hasUpper(pattern)));
  try {
    return { source: rx, regex: new RegExp(rx, ignore ? "gmi" : "gm") };
  } catch {
    return null;
  }
}

export function matchAll(regex: RegExp, text: string): RegExpExecArray[] {
  const out: RegExpExecArray[] = [];
  regex.lastIndex = 0;
  for (;;) {
    const m = regex.exec(text);
    if (m === null) {
      break;
    }
    out.push(m);
    if (m[0] === "") {
      regex.lastIndex = m.index + 1;
      if (regex.lastIndex > text.length) {
        break;
      }
    }
  }
  regex.lastIndex = 0;
  return out;
}

export function find(
  doc: Doc,
  pat: Pattern,
  from: Pos,
  forward: boolean,
  wrap: boolean,
  count: number,
): [number, number] | null {
  let at: Pos = { line: from.line, col: Math.min(from.col, doc.len(from.line)) };
  let found: [number, number] | null = null;
  for (let k = 0; k < Math.max(1, count); k++) {
    const m = pat.source.includes("\\n") ? findWhole(doc, pat, at, forward, wrap) : findLines(doc, pat, at, forward, wrap);
    if (m === null) {
      return null;
    }
    at = doc.pos(m[0]);
    found = m;
  }
  return found;
}

export function lineMatches(pat: Pattern, line: string): Array<[number, number]> {
  const out: Array<[number, number]> = [];
  let chars = 0;
  let last = 0;
  for (const m of matchAll(pat.regex, line)) {
    chars += charLen(line.slice(last, m.index));
    const len = charLen(m[0]);
    out.push([chars, chars + len]);
    chars += len;
    last = m.index + m[0].length;
  }
  return out;
}

function findLines(doc: Doc, pat: Pattern, at: Pos, forward: boolean, wrap: boolean): [number, number] | null {
  const lines = doc.lines();
  for (let step = 0; step <= lines; step++) {
    const line = forward ? (at.line + step) % lines : (at.line + lines - (step % lines)) % lines;
    if (step > 0 && !wrap && ((forward && line <= at.line) || (!forward && line >= at.line))) {
      return null;
    }
    const ms = lineMatches(pat, doc.line(line));
    let hit: [number, number] | undefined;
    if (forward) {
      if (step === 0) {
        hit = ms.find((m) => m[0] > at.col);
      } else if (step === lines) {
        hit = ms.find((m) => m[0] <= at.col);
      } else {
        hit = ms[0];
      }
    } else if (step === 0) {
      hit = [...ms].reverse().find((m) => m[0] < at.col);
    } else if (step === lines) {
      hit = [...ms].reverse().find((m) => m[0] >= at.col);
    } else {
      hit = ms[ms.length - 1];
    }
    if (hit !== undefined) {
      const start = doc.lineStart(line);
      return [start + hit[0], start + hit[1]];
    }
  }
  return null;
}

function findWhole(doc: Doc, pat: Pattern, at: Pos, forward: boolean, wrap: boolean): [number, number] | null {
  const rope = doc.rope;
  const text = rope.toString();
  const off = doc.offset(at);
  const starts: Array<[number, number]> = matchAll(pat.regex, text).map((m) => [
    rope.charOfUnit(m.index),
    rope.charOfUnit(m.index + m[0].length),
  ]);
  if (forward) {
    return starts.find((m) => m[0] > off) ?? (wrap ? (starts[0] ?? null) : null);
  }
  return [...starts].reverse().find((m) => m[0] < off) ?? (wrap ? (starts[starts.length - 1] ?? null) : null);
}

type Case = "none" | "upper" | "lower";

export function expandReplacement(rep: string, caps: ReadonlyArray<string | undefined>): string {
  let out = "";
  let one: Case = "none";
  let all: Case = "none";
  const push = (s: string): void => {
    for (const c of s) {
      if (one === "upper") {
        one = "none";
        out += c.toUpperCase();
      } else if (one === "lower") {
        one = "none";
        out += c.toLowerCase();
      } else if (all === "upper") {
        out += c.toUpperCase();
      } else if (all === "lower") {
        out += c.toLowerCase();
      } else {
        out += c;
      }
    }
  };
  const cs = Array.from(rep);
  let i = 0;
  while (i < cs.length) {
    const c = cs[i] ?? "";
    if (c === "&") {
      push(caps[0] ?? "");
    } else if (c === "\\" && i + 1 < cs.length) {
      const e = cs[i + 1] ?? "";
      i += 1;
      if (/^[0-9]$/.test(e)) {
        push(caps[Number(e)] ?? "");
      } else if (e === "r" || e === "n") {
        out += "\n";
      } else if (e === "t") {
        out += "\t";
      } else if (e === "u") {
        one = "upper";
      } else if (e === "l") {
        one = "lower";
      } else if (e === "U") {
        all = "upper";
      } else if (e === "L") {
        all = "lower";
      } else if (e === "e" || e === "E") {
        all = "none";
        one = "none";
      } else {
        push(e);
      }
    } else if (c === "\r") {
      out += "\n";
    } else {
      push(c);
    }
    i += 1;
  }
  return out;
}
