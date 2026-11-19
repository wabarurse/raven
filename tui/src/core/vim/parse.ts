import { ch, keyEq, type Key } from "./key";

export type Op =
  | "delete"
  | "change"
  | "yank"
  | "shiftRight"
  | "shiftLeft"
  | "lower"
  | "upper"
  | "tilde"
  | "join"
  | "joinNoSpace";

const OP_KEYS: Record<Op, string> = {
  delete: "d",
  change: "c",
  yank: "y",
  shiftRight: ">",
  shiftLeft: "<",
  lower: "gu",
  upper: "gU",
  tilde: "g~",
  join: "J",
  joinNoSpace: "gJ",
};

export function opKeys(op: Op): string {
  return OP_KEYS[op];
}

export type Motion =
  | { t: "left" }
  | { t: "right" }
  | { t: "leftWrap" }
  | { t: "rightWrap" }
  | { t: "up" }
  | { t: "down" }
  | { t: "downFirst" }
  | { t: "upFirst" }
  | { t: "lineFirst" }
  | { t: "wordFwd"; big: boolean }
  | { t: "wordBack"; big: boolean }
  | { t: "wordEnd"; big: boolean }
  | { t: "wordEndBack"; big: boolean }
  | { t: "lineStart" }
  | { t: "firstNonBlank" }
  | { t: "lineEnd" }
  | { t: "lastNonBlank" }
  | { t: "gotoLine"; first: boolean }
  | { t: "column" }
  | { t: "find"; c: string; forward: boolean; till: boolean }
  | { t: "repeatFind"; same: boolean }
  | { t: "matchPair" }
  | { t: "paraFwd" }
  | { t: "paraBack" }
  | { t: "sentFwd" }
  | { t: "sentBack" }
  | { t: "screenTop" }
  | { t: "screenMiddle" }
  | { t: "screenBottom" }
  | { t: "search"; pattern: string; forward: boolean }
  | { t: "searchNext"; same: boolean }
  | { t: "star"; forward: boolean; whole: boolean }
  | { t: "mark"; name: string; exact: boolean }
  | { t: "displayDown" }
  | { t: "displayUp" }
  | { t: "unmatched"; c: string };

const JUMPS = new Set<Motion["t"]>([
  "gotoLine",
  "matchPair",
  "paraFwd",
  "paraBack",
  "sentFwd",
  "sentBack",
  "screenTop",
  "screenMiddle",
  "screenBottom",
  "search",
  "searchNext",
  "star",
  "mark",
]);

export function isJump(m: Motion): boolean {
  return JUMPS.has(m.t);
}

export type TextObject =
  | { t: "word"; big: boolean }
  | { t: "sentence" }
  | { t: "paragraph" }
  | { t: "quote"; c: string }
  | { t: "block"; open: string; close: string }
  | { t: "link" }
  | { t: "emphasis" }
  | { t: "code" }
  | { t: "tag" };

export type Target = { t: "motion"; m: Motion } | { t: "object"; object: TextObject; include: boolean } | { t: "line" };

export type Force = "char" | "line";

export type InsertCmd =
  | "before"
  | "after"
  | "lineStart"
  | "lineStartCol0"
  | "lineEnd"
  | "openBelow"
  | "openAbove"
  | "lastInsert";

export type VisualMode = "char" | "line" | "block";

export type Scroll =
  | { t: "halfDown" }
  | { t: "halfUp" }
  | { t: "pageDown" }
  | { t: "pageUp" }
  | { t: "lineDown" }
  | { t: "lineUp" }
  | { t: "cursorTop"; first: boolean }
  | { t: "cursorMiddle"; first: boolean }
  | { t: "cursorBottom"; first: boolean };

export type AppKey =
  | { t: "refine" }
  | { t: "peek" }
  | { t: "back" }
  | { t: "followLink" }
  | { t: "backlinks" }
  | { t: "openUrl" }
  | { t: "toggleTask" }
  | { t: "alternateNote" }
  | { t: "writeQuit" }
  | { t: "quitDiscard" }
  | { t: "fold"; c: string }
  | { t: "help" }
  | { t: "share" };

export type Action =
  | { t: "move"; m: Motion }
  | { t: "operate"; op: Op; force: Force | null; target: Target }
  | { t: "deleteChar" }
  | { t: "deleteCharBack" }
  | { t: "deleteToEnd" }
  | { t: "changeToEnd" }
  | { t: "yankLine" }
  | { t: "substChar" }
  | { t: "substLine" }
  | { t: "put"; before: boolean; cursorAfter: boolean; indent: boolean }
  | { t: "join"; spaces: boolean }
  | { t: "toggleCase" }
  | { t: "replace"; c: string }
  | { t: "insert"; cmd: InsertCmd }
  | { t: "replaceMode" }
  | { t: "undo" }
  | { t: "redo" }
  | { t: "dot" }
  | { t: "record"; reg: string | null }
  | { t: "play"; reg: string }
  | { t: "setMark"; name: string }
  | { t: "visual"; mode: VisualMode }
  | { t: "reselect" }
  | { t: "swapEnds"; block: boolean }
  | { t: "increment"; up: boolean }
  | { t: "jumpOlder" }
  | { t: "jumpNewer" }
  | { t: "scroll"; s: Scroll }
  | { t: "cmdLine"; c: string }
  | { t: "repeatSubstitute" }
  | { t: "app"; key: AppKey }
  | { t: "cancel" };

export const SHIFT_R_IS_REFINE = true;
export const SHIFT_S_IS_SHARE = true;

export type Cmd = { reg: string | null; count: number | null; action: Action; keys: Key[] };

export type Parse = { t: "more" } | { t: "invalid" } | { t: "done"; cmd: Cmd } | { t: "needLine"; prefix: Cmd; kind: string };

const MORE: Parse = { t: "more" };
const INVALID: Parse = { t: "invalid" };

class Reader {
  readonly keys: Key[];
  i = 0;

  constructor(keys: Key[]) {
    this.keys = keys;
  }

  peek(): Key | undefined {
    return this.keys[this.i];
  }

  next(): Key | undefined {
    const k = this.peek();
    if (k !== undefined) {
      this.i += 1;
    }
    return k;
  }

  nextChar(): string | null | undefined {
    const k = this.next();
    if (k === undefined) {
      return undefined;
    }
    return k.t === "char" ? k.c : null;
  }

  count(): number | null {
    let n: number | null = null;
    for (;;) {
      const k = this.peek();
      if (k === undefined || k.t !== "char") {
        break;
      }
      const c = k.c;
      if (!/^[0-9]$/.test(c) || (c === "0" && n === null)) {
        break;
      }
      n = Math.min((n ?? 0) * 10 + Number(c), 99_999_999);
      this.i += 1;
    }
    return n;
  }
}

function mul(a: number | null, b: number | null): number | null {
  if (a === null && b === null) {
    return null;
  }
  return Math.min((a ?? 1) * (b ?? 1), 99_999_999);
}

type Step<T> = { t: "more" } | { t: "invalid" } | { t: "got"; v: T };

function got<T>(v: T): Step<T> {
  return { t: "got", v };
}

const SMORE: { t: "more" } = { t: "more" };
const SINVALID: { t: "invalid" } = { t: "invalid" };

function isAlnum(c: string): boolean {
  return /^[A-Za-z0-9]$/.test(c);
}

function simpleMotion(k: Key): Motion | null {
  if (k.t === "char") {
    switch (k.c) {
      case "h":
        return { t: "left" };
      case "l":
        return { t: "right" };
      case " ":
        return { t: "rightWrap" };
      case "j":
        return { t: "down" };
      case "k":
        return { t: "up" };
      case "+":
        return { t: "downFirst" };
      case "-":
        return { t: "upFirst" };
      case "_":
        return { t: "lineFirst" };
      case "w":
        return { t: "wordFwd", big: false };
      case "W":
        return { t: "wordFwd", big: true };
      case "b":
        return { t: "wordBack", big: false };
      case "B":
        return { t: "wordBack", big: true };
      case "e":
        return { t: "wordEnd", big: false };
      case "E":
        return { t: "wordEnd", big: true };
      case "0":
        return { t: "lineStart" };
      case "^":
        return { t: "firstNonBlank" };
      case "$":
        return { t: "lineEnd" };
      case "G":
        return { t: "gotoLine", first: false };
      case "|":
        return { t: "column" };
      case "%":
        return { t: "matchPair" };
      case "}":
        return { t: "paraFwd" };
      case "{":
        return { t: "paraBack" };
      case ")":
        return { t: "sentFwd" };
      case "(":
        return { t: "sentBack" };
      case "H":
        return { t: "screenTop" };
      case "M":
        return { t: "screenMiddle" };
      case "L":
        return { t: "screenBottom" };
      case "n":
        return { t: "searchNext", same: true };
      case "N":
        return { t: "searchNext", same: false };
      case "*":
        return { t: "star", forward: true, whole: true };
      case "#":
        return { t: "star", forward: false, whole: true };
      case ";":
        return { t: "repeatFind", same: true };
      case ",":
        return { t: "repeatFind", same: false };
      default:
        return null;
    }
  }
  if (k.t === "ctrl") {
    if (k.c === "n" || k.c === "j") {
      return { t: "down" };
    }
    if (k.c === "p") {
      return { t: "up" };
    }
    return null;
  }
  switch (k.t) {
    case "left":
      return { t: "left" };
    case "right":
      return { t: "right" };
    case "backspace":
      return { t: "leftWrap" };
    case "down":
      return { t: "down" };
    case "up":
      return { t: "up" };
    case "enter":
      return { t: "downFirst" };
    case "home":
      return { t: "lineStart" };
    case "end":
      return { t: "lineEnd" };
    default:
      return null;
  }
}

function motion(r: Reader): Step<Motion> {
  const k = r.next();
  if (k === undefined) {
    return SMORE;
  }
  const simple = simpleMotion(k);
  if (simple !== null) {
    return got(simple);
  }
  if (k.t !== "char") {
    return SINVALID;
  }
  const c = k.c;
  if (c === "f" || c === "F" || c === "t" || c === "T") {
    const n = r.next();
    if (n === undefined) {
      return SMORE;
    }
    const forward = c === "f" || c === "t";
    const till = c === "t" || c === "T";
    if (n.t === "char") {
      return got({ t: "find", c: n.c, forward, till });
    }
    if (n.t === "tab") {
      return got({ t: "find", c: "\t", forward, till });
    }
    return SINVALID;
  }
  if (c === "'" || c === "`") {
    const n = r.next();
    if (n === undefined) {
      return SMORE;
    }
    if (n.t === "char") {
      return got({ t: "mark", name: n.c, exact: c === "`" });
    }
    return SINVALID;
  }
  if (c === "g") {
    const n = r.next();
    if (n === undefined) {
      return SMORE;
    }
    if (n.t === "char") {
      switch (n.c) {
        case "g":
          return got({ t: "gotoLine", first: true });
        case "e":
          return got({ t: "wordEndBack", big: false });
        case "E":
          return got({ t: "wordEndBack", big: true });
        case "_":
          return got({ t: "lastNonBlank" });
        case "j":
          return got({ t: "displayDown" });
        case "k":
          return got({ t: "displayUp" });
        case "0":
          return got({ t: "lineStart" });
        case "^":
          return got({ t: "firstNonBlank" });
        case "$":
          return got({ t: "lineEnd" });
        case "*":
          return got({ t: "star", forward: true, whole: false });
        case "#":
          return got({ t: "star", forward: false, whole: false });
        case "'":
        case "`": {
          const m = r.next();
          if (m === undefined) {
            return SMORE;
          }
          if (m.t === "char") {
            return got({ t: "mark", name: m.c, exact: n.c === "`" });
          }
          return SINVALID;
        }
        default:
          return SINVALID;
      }
    }
    if (n.t === "down") {
      return got({ t: "displayDown" });
    }
    if (n.t === "up") {
      return got({ t: "displayUp" });
    }
    if (n.t === "home") {
      return got({ t: "lineStart" });
    }
    if (n.t === "end") {
      return got({ t: "lineEnd" });
    }
    return SINVALID;
  }
  if (c === "[" || c === "]") {
    const n = r.next();
    if (n === undefined) {
      return SMORE;
    }
    if (n.t === "char" && c === "[" && (n.c === "(" || n.c === "{")) {
      return got({ t: "unmatched", c: n.c });
    }
    if (n.t === "char" && c === "]" && (n.c === ")" || n.c === "}")) {
      return got({ t: "unmatched", c: n.c });
    }
    return SINVALID;
  }
  return SINVALID;
}

function object(r: Reader): Step<[TextObject, boolean]> {
  const ia = r.next();
  if (ia === undefined || ia.t !== "char") {
    return SINVALID;
  }
  const include = ia.c === "a";
  const k = r.next();
  if (k === undefined) {
    return SMORE;
  }
  if (k.t !== "char") {
    return SINVALID;
  }
  const c = k.c;
  let o: TextObject;
  if (c === "w") {
    o = { t: "word", big: false };
  } else if (c === "W") {
    o = { t: "word", big: true };
  } else if (c === "s") {
    o = { t: "sentence" };
  } else if (c === "p") {
    o = { t: "paragraph" };
  } else if (c === '"' || c === "'" || c === "`") {
    o = { t: "quote", c };
  } else if (c === "(" || c === ")" || c === "b") {
    o = { t: "block", open: "(", close: ")" };
  } else if (c === "[" || c === "]") {
    o = { t: "block", open: "[", close: "]" };
  } else if (c === "{" || c === "}" || c === "B") {
    o = { t: "block", open: "{", close: "}" };
  } else if (c === "<" || c === ">") {
    o = { t: "block", open: "<", close: ">" };
  } else if (c === "l") {
    o = { t: "link" };
  } else if (c === "*" || c === "_") {
    o = { t: "emphasis" };
  } else if (c === "c") {
    o = { t: "code" };
  } else if (c === "t") {
    o = { t: "tag" };
  } else {
    return SINVALID;
  }
  return got([o, include]);
}

function operator(r: Reader): Op | null {
  const save = r.i;
  const k = r.next();
  if (k === undefined) {
    return null;
  }
  if (k.t === "char") {
    if (k.c === "d") {
      return "delete";
    }
    if (k.c === "c") {
      return "change";
    }
    if (k.c === "y") {
      return "yank";
    }
    if (k.c === ">") {
      return "shiftRight";
    }
    if (k.c === "<") {
      return "shiftLeft";
    }
    if (k.c === "g") {
      const n = r.next();
      if (n !== undefined && n.t === "char") {
        if (n.c === "u") {
          return "lower";
        }
        if (n.c === "U") {
          return "upper";
        }
        if (n.c === "~") {
          return "tilde";
        }
      }
    }
  }
  r.i = save;
  return null;
}

function prefix(r: Reader): { ok: true; reg: string | null; count: number | null } | { ok: false; more: boolean } {
  let reg: string | null = null;
  let count: number | null = null;
  for (;;) {
    const n = r.count();
    if (n !== null) {
      count = mul(count, n);
      continue;
    }
    const k = r.peek();
    if (k !== undefined && k.t === "char" && k.c === '"') {
      r.next();
      const c = r.next();
      if (c === undefined) {
        return { ok: false, more: true };
      }
      if (c.t === "char" && (isAlnum(c.c) || "\"-_+*/.:".includes(c.c))) {
        reg = c.c;
      } else {
        return { ok: false, more: false };
      }
      continue;
    }
    break;
  }
  return { ok: true, reg, count };
}

export function parseNormal(keys: Key[]): Parse {
  return parse(keys, false);
}

export function parseVisual(keys: Key[]): Parse {
  return parse(keys, true);
}

function fromStep<T>(s: Step<T>, done: (v: T) => Parse): Parse {
  if (s.t === "more") {
    return MORE;
  }
  if (s.t === "invalid") {
    return INVALID;
  }
  return done(s.v);
}

function parse(keys: Key[], visual: boolean): Parse {
  const r = new Reader(keys);
  const pre = prefix(r);
  if (!pre.ok) {
    return pre.more ? MORE : INVALID;
  }
  const { reg, count } = pre;
  const start = r.i;
  const done = (action: Action, cnt: number | null): Parse => ({
    t: "done",
    cmd: { reg, count: cnt, action, keys: keys.slice(start, r.i) },
  });
  const first = r.peek();
  if (first === undefined) {
    return MORE;
  }
  const firstIsIA = first.t === "char" && (first.c === "i" || first.c === "a");
  if (visual) {
    const a = visualAction(r);
    if (a !== null) {
      return fromStep(a, (v) => done(v, count));
    }
    r.i = start;
    if (firstIsIA) {
      return fromStep(object(r), ([o, include]) =>
        done({ t: "operate", op: "yank", force: null, target: { t: "object", object: o, include } }, count),
      );
    }
  }
  if (!visual) {
    const op = operator(r);
    if (op !== null) {
      const opEnd = r.i;
      const count2 = r.count();
      const total = mul(count, count2);
      let force: Force | null = null;
      const fk = r.peek();
      if (fk !== undefined && fk.t === "char" && fk.c === "v") {
        r.next();
        force = "char";
      } else if (fk !== undefined && fk.t === "char" && fk.c === "V") {
        r.next();
        force = "line";
      }
      const k = r.peek();
      if (k === undefined) {
        return MORE;
      }
      const ok = opKeys(op);
      const last = ok.slice(-1);
      let doubled = false;
      if (k.t === "char" && k.c === last && ok.length === 1) {
        doubled = true;
      } else if (k.t === "char" && ok.length === 2 && k.c === last) {
        doubled = true;
      } else if (k.t === "char" && k.c === "g" && ok.length === 2) {
        const d = keys[r.i + 1];
        if (d === undefined) {
          return MORE;
        }
        if (d.t === "char" && d.c === last) {
          r.next();
          doubled = true;
        }
      }
      const cmdKeys: Key[] = keys.slice(start, opEnd);
      if (force !== null) {
        cmdKeys.push(ch(force === "char" ? "v" : "V"));
      }
      if (doubled) {
        r.next();
        cmdKeys.push(ch(last));
        return { t: "done", cmd: { reg, count: total, action: { t: "operate", op, force, target: { t: "line" } }, keys: cmdKeys } };
      }
      if (k.t === "char" && (k.c === "/" || k.c === "?")) {
        r.next();
        const kind = k.c;
        cmdKeys.push(k);
        return {
          t: "needLine",
          prefix: {
            reg,
            count: total,
            action: { t: "operate", op, force, target: { t: "motion", m: { t: "search", pattern: "", forward: kind === "/" } } },
            keys: cmdKeys,
          },
          kind,
        };
      }
      const targetStart = r.i;
      if (k.t === "char" && (k.c === "i" || k.c === "a")) {
        return fromStep(object(r), ([o, include]) => {
          cmdKeys.push(...keys.slice(targetStart, r.i));
          return {
            t: "done",
            cmd: { reg, count: total, action: { t: "operate", op, force, target: { t: "object", object: o, include } }, keys: cmdKeys },
          };
        });
      }
      return fromStep(motion(r), (m) => {
        cmdKeys.push(...keys.slice(targetStart, r.i));
        return {
          t: "done",
          cmd: { reg, count: total, action: { t: "operate", op, force, target: { t: "motion", m } }, keys: cmdKeys },
        };
      });
    }
  }
  r.i = start;
  if (!visual) {
    const a = normalAction(r);
    if (a !== null) {
      return fromStep(a, (v) => done(v, count));
    }
  }
  r.i = start;
  if (first.t === "char" && (first.c === "/" || first.c === "?")) {
    r.next();
    const kind = first.c;
    return {
      t: "needLine",
      prefix: { reg, count, action: { t: "move", m: { t: "search", pattern: "", forward: kind === "/" } }, keys: [first] },
      kind,
    };
  }
  return fromStep(motion(r), (m) => done({ t: "move", m }, count));
}

function app(key: AppKey): Action {
  return { t: "app", key };
}

function scroll(s: Scroll): Action {
  return { t: "scroll", s };
}

function normalAction(r: Reader): Step<Action> | null {
  const k = r.next();
  if (k === undefined) {
    return null;
  }
  if (k.t === "delete") {
    return got({ t: "deleteChar" });
  }
  if (k.t === "tab") {
    return got({ t: "jumpNewer" });
  }
  if (k.t === "pageDown") {
    return got(scroll({ t: "pageDown" }));
  }
  if (k.t === "pageUp") {
    return got(scroll({ t: "pageUp" }));
  }
  if (k.t === "esc") {
    return got({ t: "cancel" });
  }
  if (k.t === "ctrl") {
    switch (k.c) {
      case "z":
        return got({ t: "undo" });
      case "r":
        return got({ t: "redo" });
      case "v":
        return got({ t: "visual", mode: "block" });
      case "a":
        return got({ t: "increment", up: true });
      case "x":
        return got({ t: "increment", up: false });
      case "o":
        return got({ t: "jumpOlder" });
      case "d":
        return got(scroll({ t: "halfDown" }));
      case "u":
        return got(scroll({ t: "halfUp" }));
      case "f":
        return got(scroll({ t: "pageDown" }));
      case "b":
        return got(scroll({ t: "pageUp" }));
      case "e":
        return got(scroll({ t: "lineDown" }));
      case "y":
        return got(scroll({ t: "lineUp" }));
      case "l":
        return got(app({ t: "toggleTask" }));
      case "^":
      case "6":
        return got(app({ t: "alternateNote" }));
      default:
        return null;
    }
  }
  if (k.t !== "char") {
    return null;
  }
  switch (k.c) {
    case "x":
      return got({ t: "deleteChar" });
    case "X":
      return got({ t: "deleteCharBack" });
    case "D":
      return got({ t: "deleteToEnd" });
    case "C":
      return got({ t: "changeToEnd" });
    case "Y":
      return got({ t: "yankLine" });
    case "s":
      return got({ t: "substChar" });
    case "S":
      return got(SHIFT_S_IS_SHARE ? app({ t: "share" }) : { t: "substLine" });
    case "p":
      return got({ t: "put", before: false, cursorAfter: false, indent: false });
    case "P":
      return got({ t: "put", before: true, cursorAfter: false, indent: false });
    case "J":
      return got({ t: "join", spaces: true });
    case "~":
      return got({ t: "toggleCase" });
    case "r": {
      const n = r.next();
      if (n === undefined) {
        return SMORE;
      }
      if (n.t === "char") {
        return got({ t: "replace", c: n.c });
      }
      if (n.t === "enter") {
        return got({ t: "replace", c: "\n" });
      }
      if (n.t === "tab") {
        return got({ t: "replace", c: "\t" });
      }
      return got({ t: "cancel" });
    }
    case "i":
      return got({ t: "insert", cmd: "before" });
    case "a":
      return got({ t: "insert", cmd: "after" });
    case "I":
      return got({ t: "insert", cmd: "lineStart" });
    case "A":
      return got({ t: "insert", cmd: "lineEnd" });
    case "o":
      return got({ t: "insert", cmd: "openBelow" });
    case "O":
      return got({ t: "insert", cmd: "openAbove" });
    case "R":
      return got(SHIFT_R_IS_REFINE ? app({ t: "refine" }) : { t: "replaceMode" });
    case "u":
      return got({ t: "undo" });
    case ".":
      return got({ t: "dot" });
    case "q": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      if (c !== null && (isAlnum(c) || c === '"')) {
        return got({ t: "record", reg: c });
      }
      return SINVALID;
    }
    case "@": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      if (c !== null && (isAlnum(c) || c === "@" || c === '"' || c === ":")) {
        return got({ t: "play", reg: c });
      }
      return SINVALID;
    }
    case "m": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      if (c !== null && (/^[A-Za-z]$/.test(c) || "'`[]<>".includes(c))) {
        return got({ t: "setMark", name: c });
      }
      return SINVALID;
    }
    case "v":
      return got({ t: "visual", mode: "char" });
    case "V":
      return got({ t: "visual", mode: "line" });
    case ":":
      return got({ t: "cmdLine", c: ":" });
    case "&":
      return got({ t: "repeatSubstitute" });
    case "K":
      return got(app({ t: "peek" }));
    case "Q":
      return got(app({ t: "back" }));
    case "Z": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      if (c === "Z") {
        return got(app({ t: "writeQuit" }));
      }
      if (c === "Q") {
        return got(app({ t: "quitDiscard" }));
      }
      return SINVALID;
    }
    case "z": {
      const n = r.next();
      if (n === undefined) {
        return SMORE;
      }
      if (n.t === "enter") {
        return got(scroll({ t: "cursorTop", first: true }));
      }
      if (n.t !== "char") {
        return SINVALID;
      }
      switch (n.c) {
        case "t":
          return got(scroll({ t: "cursorTop", first: false }));
        case "z":
          return got(scroll({ t: "cursorMiddle", first: false }));
        case ".":
          return got(scroll({ t: "cursorMiddle", first: true }));
        case "b":
          return got(scroll({ t: "cursorBottom", first: false }));
        case "-":
          return got(scroll({ t: "cursorBottom", first: true }));
        case "a":
        case "o":
        case "c":
        case "A":
        case "O":
        case "C":
        case "R":
        case "M":
          return got(app({ t: "fold", c: n.c }));
        default:
          return SINVALID;
      }
    }
    case "]":
    case "[": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      if (c === "p") {
        return got({ t: "put", before: k.c === "[", cursorAfter: false, indent: true });
      }
      if (c === "P") {
        return got({ t: "put", before: true, cursorAfter: false, indent: true });
      }
      return null;
    }
    case "g": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      switch (c) {
        case "J":
          return got({ t: "join", spaces: false });
        case "i":
          return got({ t: "insert", cmd: "lastInsert" });
        case "I":
          return got({ t: "insert", cmd: "lineStartCol0" });
        case "v":
          return got({ t: "reselect" });
        case "p":
          return got({ t: "put", before: false, cursorAfter: true, indent: false });
        case "P":
          return got({ t: "put", before: true, cursorAfter: true, indent: false });
        case "R":
          return got({ t: "replaceMode" });
        case "d":
          return got(app({ t: "followLink" }));
        case "r":
          return got(app({ t: "backlinks" }));
        case "x":
          return got(app({ t: "openUrl" }));
        case "&":
          return got({ t: "repeatSubstitute" });
        default:
          return null;
      }
    }
    default:
      return null;
  }
}

function visualAction(r: Reader): Step<Action> | null {
  const k = r.next();
  if (k === undefined) {
    return null;
  }
  const op = (o: Op): Action => ({ t: "operate", op: o, force: null, target: { t: "line" } });
  if (k.t === "delete") {
    return got(op("delete"));
  }
  if (k.t === "esc") {
    return got({ t: "cancel" });
  }
  if (k.t === "ctrl") {
    switch (k.c) {
      case "v":
        return got({ t: "visual", mode: "block" });
      case "a":
        return got({ t: "increment", up: true });
      case "x":
        return got({ t: "increment", up: false });
      case "c":
        return got({ t: "cancel" });
      case "d":
        return got(scroll({ t: "halfDown" }));
      case "u":
        return got(scroll({ t: "halfUp" }));
      case "f":
        return got(scroll({ t: "pageDown" }));
      case "b":
        return got(scroll({ t: "pageUp" }));
      case "e":
        return got(scroll({ t: "lineDown" }));
      case "y":
        return got(scroll({ t: "lineUp" }));
      default:
        return null;
    }
  }
  if (k.t !== "char") {
    return null;
  }
  switch (k.c) {
    case "d":
    case "x":
      return got(op("delete"));
    case "X":
    case "D":
      return got({ t: "deleteToEnd" });
    case "c":
    case "s":
      return got(op("change"));
    case "C":
    case "S":
      return got({ t: "changeToEnd" });
    case "y":
      return got(op("yank"));
    case "Y":
      return got({ t: "yankLine" });
    case ">":
      return got(op("shiftRight"));
    case "<":
      return got(op("shiftLeft"));
    case "~":
      return got(op("tilde"));
    case "u":
      return got(op("lower"));
    case "U":
      return got(op("upper"));
    case "J":
      return got(op("join"));
    case "r": {
      const n = r.next();
      if (n === undefined) {
        return SMORE;
      }
      if (n.t === "char") {
        return got({ t: "replace", c: n.c });
      }
      if (n.t === "enter") {
        return got({ t: "replace", c: "\n" });
      }
      return got({ t: "cancel" });
    }
    case "p":
      return got({ t: "put", before: false, cursorAfter: false, indent: false });
    case "P":
      return got({ t: "put", before: true, cursorAfter: false, indent: false });
    case "o":
      return got({ t: "swapEnds", block: false });
    case "O":
      return got({ t: "swapEnds", block: true });
    case "v":
      return got({ t: "visual", mode: "char" });
    case "V":
      return got({ t: "visual", mode: "line" });
    case "I":
      return got({ t: "insert", cmd: "lineStart" });
    case "A":
      return got({ t: "insert", cmd: "lineEnd" });
    case ":":
      return got({ t: "cmdLine", c: ":" });
    case "R":
      return SHIFT_R_IS_REFINE ? got(app({ t: "refine" })) : null;
    case "g": {
      const c = r.nextChar();
      if (c === undefined) {
        return SMORE;
      }
      switch (c) {
        case "J":
          return got(op("joinNoSpace"));
        case "v":
          return got({ t: "reselect" });
        case "u":
          return got(op("lower"));
        case "U":
          return got(op("upper"));
        case "~":
          return got(op("tilde"));
        default:
          return null;
      }
    }
    default:
      return null;
  }
}

export function sameKeys(a: Key[], b: Key[]): boolean {
  return a.length === b.length && a.every((k, i) => {
    const o = b[i];
    return o !== undefined && keyEq(k, o);
  });
}
