import { charCode, code, codeEq, isUpper, keyEvent, type KeyCode, type KeyEvent, type NamedCode } from "../keys";

export type Chord = { code: KeyCode; ctrl: boolean; alt: boolean; shift: boolean };

export function key(c: KeyCode): Chord {
  return { code: c, ctrl: false, alt: false, shift: false };
}

export function named(t: NamedCode): Chord {
  return key(code(t));
}

export function char(c: string): Chord {
  return key(charCode(c));
}

export function ctrl(c: string): Chord {
  return withCtrl(char(c));
}

export function withCtrl(c: Chord): Chord {
  return { ...c, ctrl: true };
}

export function alt(c: Chord): Chord {
  return { ...c, alt: true };
}

export function shift(c: Chord): Chord {
  return { ...c, shift: true };
}

export function chordEq(a: Chord, b: Chord): boolean {
  return codeEq(a.code, b.code) && a.ctrl === b.ctrl && a.alt === b.alt && a.shift === b.shift;
}

export function sameChord(a: Chord | null, b: Chord | null): boolean {
  if (a === null || b === null) {
    return a === b;
  }
  return chordEq(a, b);
}

export function fromEvent(ev: KeyEvent): Chord {
  const ctrlOn = ev.mods.ctrl || ev.mods.super;
  const altOn = ev.mods.alt;
  const shiftOn = ev.mods.shift;
  const c = ev.code;
  if (c.t === "char") {
    if (ctrlOn || altOn) {
      const lower = [...c.c.toLowerCase()][0] ?? c.c;
      return { code: charCode(lower), ctrl: ctrlOn, alt: altOn, shift: shiftOn || isUpper(c.c) };
    }
    return char(c.c);
  }
  if (c.t === "backTab") {
    return { code: c, ctrl: ctrlOn, alt: altOn, shift: false };
  }
  if (c.t === "tab" && shiftOn) {
    return { code: code("backTab"), ctrl: ctrlOn, alt: altOn, shift: false };
  }
  return { code: c, ctrl: ctrlOn, alt: altOn, shift: shiftOn };
}

export function toEvent(c: Chord): KeyEvent {
  return keyEvent(c.code, { ctrl: c.ctrl, alt: c.alt, shift: c.shift || c.code.t === "backTab" });
}

export function legacyForm(chord: Chord): Chord {
  const c = chord.code;
  const altOn = chord.alt;
  if (c.t === "char" && chord.ctrl) {
    const folded = foldCtrl(c.c);
    if (folded.t === "char") {
      return { code: folded, ctrl: true, alt: altOn, shift: false };
    }
    return { code: folded, ctrl: false, alt: altOn, shift: false };
  }
  if (c.t === "enter" || c.t === "tab" || c.t === "esc") {
    return { code: c, ctrl: false, alt: altOn, shift: false };
  }
  if (c.t === "backspace" && chord.ctrl) {
    return { code: charCode("h"), ctrl: true, alt: altOn, shift: false };
  }
  if (c.t === "backspace") {
    return { code: c, ctrl: false, alt: altOn, shift: false };
  }
  return chord;
}

function foldCtrl(c: string): KeyCode {
  switch (c) {
    case "i":
      return code("tab");
    case "m":
    case "j":
      return code("enter");
    case "[":
      return code("esc");
    case "\\":
      return charCode("4");
    case "]":
      return charCode("5");
    case "^":
      return charCode("6");
    case "/":
    case "_":
      return charCode("7");
    default:
      return charCode(c);
  }
}
