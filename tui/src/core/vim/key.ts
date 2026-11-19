export type NamedKey =
  | "esc"
  | "enter"
  | "backspace"
  | "delete"
  | "tab"
  | "shiftTab"
  | "up"
  | "down"
  | "left"
  | "right"
  | "home"
  | "end"
  | "pageUp"
  | "pageDown"
  | "wordLeft"
  | "wordRight";

export type Key = { t: "char"; c: string } | { t: "ctrl"; c: string } | { t: NamedKey };

export function ch(c: string): Key {
  return { t: "char", c };
}

export function ctrl(c: string): Key {
  return { t: "ctrl", c };
}

export function named(t: NamedKey): Key {
  return { t };
}

export function keyEq(a: Key, b: Key): boolean {
  if (a.t === "char" || a.t === "ctrl") {
    return b.t === a.t && b.c === a.c;
  }
  return a.t === b.t;
}

export function isChar(k: Key, c: string): boolean {
  return k.t === "char" && k.c === c;
}

export function isCtrl(k: Key, c: string): boolean {
  return k.t === "ctrl" && k.c === c;
}

export function normalize(k: Key): Key {
  if (k.t !== "ctrl") {
    return k;
  }
  if (k.c === "[") {
    return named("esc");
  }
  if (k.c === "m") {
    return named("enter");
  }
  if (k.c === "i") {
    return named("tab");
  }
  if (k.c === "h") {
    return named("backspace");
  }
  if (/^[A-Z]$/.test(k.c)) {
    return ctrl(k.c.toLowerCase());
  }
  return k;
}

const PRIVATE: ReadonlyArray<readonly [NamedKey, string]> = [
  ["backspace", "\u{e000}"],
  ["delete", "\u{e001}"],
  ["shiftTab", "\u{e002}"],
  ["up", "\u{e003}"],
  ["down", "\u{e004}"],
  ["left", "\u{e005}"],
  ["right", "\u{e006}"],
  ["home", "\u{e007}"],
  ["end", "\u{e008}"],
  ["pageUp", "\u{e009}"],
  ["pageDown", "\u{e00a}"],
  ["wordLeft", "\u{e00b}"],
  ["wordRight", "\u{e00c}"],
];

export function toRegisterChar(k: Key): string {
  if (k.t === "char") {
    return k.c;
  }
  if (k.t === "ctrl") {
    return String.fromCharCode((k.c.charCodeAt(0) & 0xff) & 0x1f);
  }
  if (k.t === "esc") {
    return "\x1b";
  }
  if (k.t === "enter") {
    return "\r";
  }
  if (k.t === "tab") {
    return "\t";
  }
  for (const [name, c] of PRIVATE) {
    if (name === k.t) {
      return c;
    }
  }
  return "";
}

export function fromRegisterChar(c: string): Key {
  if (c === "\x1b") {
    return named("esc");
  }
  if (c === "\r" || c === "\n") {
    return named("enter");
  }
  if (c === "\t") {
    return named("tab");
  }
  if (c === "\x08") {
    return named("backspace");
  }
  for (const [name, p] of PRIVATE) {
    if (p === c) {
      return named(name);
    }
  }
  const code = c.codePointAt(0) ?? 0;
  if (code < 0x20) {
    return ctrl(String.fromCharCode(code | 0x60));
  }
  return ch(c);
}

function namedKey(name: string): Key | null {
  const lower = name.toLowerCase();
  switch (lower) {
    case "esc":
      return named("esc");
    case "cr":
    case "enter":
    case "return":
      return named("enter");
    case "bs":
      return named("backspace");
    case "del":
      return named("delete");
    case "tab":
      return named("tab");
    case "s-tab":
      return named("shiftTab");
    case "up":
      return named("up");
    case "down":
      return named("down");
    case "left":
      return named("left");
    case "right":
      return named("right");
    case "home":
      return named("home");
    case "end":
      return named("end");
    case "pageup":
      return named("pageUp");
    case "pagedown":
      return named("pageDown");
    case "c-left":
    case "s-left":
      return named("wordLeft");
    case "c-right":
    case "s-right":
      return named("wordRight");
    case "lt":
      return ch("<");
    case "bar":
      return ch("|");
    case "bslash":
      return ch("\\");
    case "space":
      return ch(" ");
    default: {
      if (!lower.startsWith("c-")) {
        return null;
      }
      const rest = Array.from(lower.slice(2));
      if (rest.length !== 1) {
        return null;
      }
      return normalize(ctrl(rest[0] ?? ""));
    }
  }
}

export function parseKeys(notation: string): Key[] {
  const cs = Array.from(notation);
  const keys: Key[] = [];
  let i = 0;
  while (i < cs.length) {
    const c = cs[i] ?? "";
    if (c === "<") {
      const close = cs.indexOf(">", i + 1);
      if (close > i) {
        const key = namedKey(cs.slice(i + 1, close).join(""));
        if (key !== null) {
          keys.push(key);
          i = close + 1;
          continue;
        }
      }
    }
    keys.push(ch(c));
    i += 1;
  }
  return keys;
}

const NOTATION: Record<NamedKey, string> = {
  esc: "<Esc>",
  enter: "<CR>",
  backspace: "<BS>",
  delete: "<Del>",
  tab: "<Tab>",
  shiftTab: "<S-Tab>",
  up: "<Up>",
  down: "<Down>",
  left: "<Left>",
  right: "<Right>",
  home: "<Home>",
  end: "<End>",
  pageUp: "<PageUp>",
  pageDown: "<PageDown>",
  wordLeft: "<C-Left>",
  wordRight: "<C-Right>",
};

export function keyNotation(k: Key): string {
  if (k.t === "char") {
    return k.c === "<" ? "<lt>" : k.c;
  }
  if (k.t === "ctrl") {
    return `<C-${k.c}>`;
  }
  return NOTATION[k.t];
}
