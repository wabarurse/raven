import type { ParsedKey } from "@opentui/core";
import { charCode, code, type KeyCode, type KeyEvent, type KeyKind } from "../app/keys";

const NAMED: Record<string, KeyCode> = {
  return: code("enter"),
  enter: code("enter"),
  linefeed: code("enter"),
  escape: code("esc"),
  backspace: code("backspace"),
  delete: code("delete"),
  insert: code("insert"),
  tab: code("tab"),
  left: code("left"),
  right: code("right"),
  up: code("up"),
  down: code("down"),
  home: code("home"),
  end: code("end"),
  pageup: code("pageUp"),
  pagedown: code("pageDown"),
  space: charCode(" "),
};

function kindOf(k: ParsedKey): KeyKind {
  if (k.eventType === "release") {
    return "release";
  }
  return k.repeated === true ? "repeat" : "press";
}

function keyCode(k: ParsedKey): KeyCode | null {
  const named = NAMED[k.name];
  if (named !== undefined) {
    return k.name === "tab" && k.shift ? code("backTab") : named;
  }
  const f = /^f([0-9]{1,2})$/.exec(k.name);
  if (f !== null) {
    return { t: "f", n: Number(f[1]) };
  }
  const chars = [...k.sequence];
  if (chars.length === 1 && !k.ctrl && !k.option && !k.meta) {
    const c = chars[0] ?? "";
    if ((c.codePointAt(0) ?? 0) >= 0x20 && c !== "\x7f") {
      return charCode(c);
    }
  }
  const names = [...k.name];
  if (names.length === 1) {
    const c = names[0] ?? "";
    return charCode(k.shift && c.toUpperCase() !== c ? c.toUpperCase() : c);
  }
  return null;
}

export function toKeyEvent(k: ParsedKey): KeyEvent | null {
  const c = keyCode(k);
  if (c === null) {
    return null;
  }
  const isChar = c.t === "char";
  const shift = isChar ? k.shift && (k.ctrl || k.option || k.meta) : k.shift || c.t === "backTab";
  return {
    code: c,
    mods: { ctrl: k.ctrl, alt: k.option || k.meta, shift: shift || (isChar && c.c.toLowerCase() !== c.c), super: k.super === true },
    kind: kindOf(k),
  };
}
