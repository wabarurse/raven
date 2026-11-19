export type Base =
  | { t: "number"; n: number }
  | { t: "current" }
  | { t: "last" }
  | { t: "mark"; m: string }
  | { t: "search"; pattern: string; forward: boolean };

export type Address = { base: Base | null; offset: number };

export type Range =
  | { t: "none" }
  | { t: "whole" }
  | { t: "one"; a: Address }
  | { t: "two"; a: Address; b: Address; semi: boolean };

export type ExCommand = { range: Range; name: string; bang: boolean; args: string };

export function exIs(cmd: ExCommand, full: string, min: number): boolean {
  const n = cmd.name.length;
  return n >= min && n <= full.length && full.startsWith(cmd.name);
}

export type ExParseError = { t: "badRange"; text: string } | { t: "trailing"; text: string };

export type ExParse = { ok: true; data: ExCommand } | { ok: false; error: ExParseError };

const S_WORDS = new Set([
  "set",
  "setlocal",
  "setglobal",
  "se",
  "share",
  "settings",
  "sync",
  "suspend",
  "sus",
  "substitute",
  "su",
  "sub",
  "subs",
  "subst",
  "substi",
  "substit",
  "substitu",
  "substitut",
  "sort",
  "sor",
  "split",
  "sp",
  "source",
  "so",
  "silent",
  "sil",
  "stop",
  "st",
  "sleep",
  "sl",
  "startinsert",
  "star",
  "smagic",
  "snomagic",
  "sm",
  "sno",
]);

function isSWord(word: string): boolean {
  return S_WORDS.has(word) || (word.length > 1 && !Array.from(word.slice(1)).every((c) => "cegiInp#lr&".includes(c)));
}

function isAlpha(c: string | undefined): boolean {
  return c !== undefined && /^[A-Za-z]$/.test(c);
}

function isDigit(c: string | undefined): boolean {
  return c !== undefined && /^[0-9]$/.test(c);
}

class Cursor {
  readonly cs: string[];
  i = 0;

  constructor(text: string) {
    this.cs = Array.from(text);
  }

  at(k: number): string | undefined {
    return this.cs[k];
  }

  get c(): string | undefined {
    return this.cs[this.i];
  }

  skipBlanks(): void {
    while (this.c === " " || this.c === "\t") {
      this.i += 1;
    }
  }
}

const CURRENT: Address = { base: { t: "current" }, offset: 0 };

function parseAddress(r: Cursor): { ok: true; data: Address | null } | { ok: false; error: ExParseError } {
  r.skipBlanks();
  let base: Base | null = null;
  const c = r.c;
  if (c === ".") {
    r.i += 1;
    base = { t: "current" };
  } else if (c === "$") {
    r.i += 1;
    base = { t: "last" };
  } else if (c === "'") {
    const m = r.at(r.i + 1);
    if (m === undefined) {
      return { ok: false, error: { t: "badRange", text: "'" } };
    }
    r.i += 2;
    base = { t: "mark", m };
  } else if (c === "/" || c === "?") {
    const d = c;
    r.i += 1;
    let pattern = "";
    for (;;) {
      const x = r.c;
      if (x === undefined) {
        break;
      }
      if (x === d) {
        r.i += 1;
        break;
      }
      if (x === "\\" && r.at(r.i + 1) === d) {
        pattern += d;
        r.i += 2;
        continue;
      }
      pattern += x;
      r.i += 1;
    }
    base = { t: "search", pattern, forward: d === "/" };
  } else if (isDigit(c)) {
    let n = 0;
    while (isDigit(r.c)) {
      n = Math.min(n * 10 + Number(r.c), Number.MAX_SAFE_INTEGER);
      r.i += 1;
    }
    base = { t: "number", n };
  }
  let offset = 0;
  let anyOffset = false;
  for (;;) {
    const x = r.c;
    if (x !== "+" && x !== "-") {
      break;
    }
    r.i += 1;
    let n = 0;
    let digits = false;
    while (isDigit(r.c)) {
      n = n * 10 + Number(r.c);
      digits = true;
      r.i += 1;
    }
    if (!digits) {
      n = 1;
    }
    offset += x === "+" ? n : -n;
    anyOffset = true;
  }
  if (base === null && !anyOffset) {
    return { ok: true, data: null };
  }
  return { ok: true, data: { base, offset } };
}

function parseRange(r: Cursor): { ok: true; data: Range } | { ok: false; error: ExParseError } {
  if (r.c === "%") {
    r.i += 1;
    return { ok: true, data: { t: "whole" } };
  }
  const first = parseAddress(r);
  if (!first.ok) {
    return first;
  }
  if (first.data === null) {
    if (r.c === "," || r.c === ";") {
      const semi = r.c === ";";
      r.i += 1;
      const second = parseAddress(r);
      if (!second.ok) {
        return second;
      }
      return { ok: true, data: { t: "two", a: CURRENT, b: second.data ?? CURRENT, semi } };
    }
    return { ok: true, data: { t: "none" } };
  }
  r.skipBlanks();
  const sep = r.c;
  if (sep === "," || sep === ";") {
    r.i += 1;
    r.skipBlanks();
    const second = parseAddress(r);
    if (!second.ok) {
      return second;
    }
    return { ok: true, data: { t: "two", a: first.data, b: second.data ?? CURRENT, semi: sep === ";" } };
  }
  return { ok: true, data: { t: "one", a: first.data } };
}

export function parseEx(line: string): ExParse {
  const r = new Cursor(line);
  r.skipBlanks();
  while (r.c === ":") {
    r.i += 1;
    r.skipBlanks();
  }
  const range = parseRange(r);
  if (!range.ok) {
    return range;
  }
  r.skipBlanks();
  const start = r.i;
  const c = r.c;
  if (isAlpha(c)) {
    while (isAlpha(r.c)) {
      r.i += 1;
    }
    const word = r.cs.slice(start, r.i).join("");
    if (word.startsWith("s") && !isSWord(word)) {
      r.i = start + 1;
    }
  } else if (c !== undefined && "&<>!=~#@*".includes(c)) {
    r.i += 1;
    if (c === "<" || c === ">") {
      while (r.c === c) {
        r.i += 1;
      }
    }
    if (c === "&" && r.c === "&") {
      r.i += 1;
    }
  }
  const name = r.cs.slice(start, r.i).join("");
  let bang = false;
  if (r.c === "!" && name !== "" && name !== "!") {
    bang = true;
    r.i += 1;
  }
  const rest = r.cs.slice(r.i).join("");
  return { ok: true, data: { range: range.data, name, bang, args: rest.replace(/^\s+/u, "") } };
}

export type Substitute = {
  pattern: string | null;
  replacement: string | null;
  global: boolean;
  ignoreCase: boolean | null;
  countOnly: boolean;
  noError: boolean;
  keepFlags: boolean;
  count: number | null;
};

export function parseSubstitute(args: string): Substitute {
  const cs = Array.from(args);
  const sub: Substitute = {
    pattern: null,
    replacement: null,
    global: false,
    ignoreCase: null,
    countOnly: false,
    noError: false,
    keepFlags: false,
    count: null,
  };
  let i = 0;
  const d = cs[0];
  if (d !== undefined && !/^[\p{L}\p{N}]$/u.test(d) && d !== " " && d !== '"' && d !== "|" && d !== "&") {
    i = 1;
    const part = (): [string, boolean] => {
      let s = "";
      for (;;) {
        const c = cs[i];
        if (c === undefined) {
          break;
        }
        if (c === d) {
          i += 1;
          return [s, true];
        }
        if (c === "\\" && cs[i + 1] === d) {
          s += d;
          i += 2;
          continue;
        }
        if (c === "\\" && i + 1 < cs.length) {
          s += c + (cs[i + 1] ?? "");
          i += 2;
          continue;
        }
        s += c;
        i += 1;
      }
      return [s, false];
    };
    const [pattern, closed] = part();
    sub.pattern = pattern;
    sub.replacement = closed ? part()[0] : "";
  }
  for (;;) {
    const c = cs[i];
    if (c === undefined) {
      break;
    }
    if (c === "&" && (i === 0 || cs[i - 1] === cs[0])) {
      sub.keepFlags = true;
    } else if (c === "g") {
      sub.global = !sub.global;
    } else if (c === "i") {
      sub.ignoreCase = true;
    } else if (c === "I") {
      sub.ignoreCase = false;
    } else if (c === "n") {
      sub.countOnly = true;
    } else if (c === "e") {
      sub.noError = true;
    } else if (!"crp#l".includes(c)) {
      break;
    }
    i += 1;
  }
  while (cs[i] === " ") {
    i += 1;
  }
  let digits = "";
  while (isDigit(cs[i])) {
    digits += cs[i] ?? "";
    i += 1;
  }
  if (digits !== "") {
    sub.count = Number(digits);
  }
  return sub;
}
