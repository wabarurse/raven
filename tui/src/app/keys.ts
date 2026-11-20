export type NamedCode =
  | "enter"
  | "tab"
  | "backTab"
  | "esc"
  | "backspace"
  | "delete"
  | "insert"
  | "left"
  | "right"
  | "up"
  | "down"
  | "home"
  | "end"
  | "pageUp"
  | "pageDown"
  | "null";

export type KeyCode = { t: "char"; c: string } | { t: "f"; n: number } | { t: NamedCode };

export type Modifiers = { ctrl: boolean; alt: boolean; shift: boolean; super: boolean };

export type KeyKind = "press" | "repeat" | "release";

export type KeyEvent = { code: KeyCode; mods: Modifiers; kind: KeyKind };

export const NO_MODS: Modifiers = { ctrl: false, alt: false, shift: false, super: false };

export function code(t: NamedCode): KeyCode {
  return { t };
}

export function charCode(c: string): KeyCode {
  return { t: "char", c };
}

export function codeEq(a: KeyCode, b: KeyCode): boolean {
  if (a.t === "char") {
    return b.t === "char" && a.c === b.c;
  }
  if (a.t === "f") {
    return b.t === "f" && a.n === b.n;
  }
  return a.t === b.t;
}

export function keyEvent(c: KeyCode, mods: Partial<Modifiers> = {}): KeyEvent {
  return { code: c, mods: { ...NO_MODS, ...mods }, kind: "press" };
}

export function charKey(c: string, mods: Partial<Modifiers> = {}): KeyEvent {
  return keyEvent(charCode(c), mods);
}

export function namedKey(t: NamedCode, mods: Partial<Modifiers> = {}): KeyEvent {
  return keyEvent(code(t), mods);
}

export function isUpper(c: string): boolean {
  return c.toLowerCase() !== c && c.toUpperCase() === c;
}

export function isControlChar(c: string): boolean {
  const cp = c.codePointAt(0) ?? 0;
  return cp < 0x20 || (cp >= 0x7f && cp < 0xa0);
}
