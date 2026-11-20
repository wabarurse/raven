import { describe, expect, test } from "bun:test";
import { charKey } from "../../src/app/keys";
import {
  alt,
  bindings,
  char,
  chordEq,
  CONTEXTS,
  ctrl,
  fromEvent,
  legacyForm,
  named,
  resolveIn,
  sameChord,
  shift,
  targetEq,
  toEvent,
  withCtrl,
  type Binding,
  type Chord,
  type Context,
  type KeyMode,
  type Target,
} from "../../src/app/keymap";
import { modeOf, targetSeq } from "../kit/keymap";

function same(a: Target | null, b: Target): boolean {
  return a !== null && targetEq(a, b);
}

describe("chord", () => {
  test("folds the way a legacy terminal does", () => {
    expect(legacyForm(ctrl("i"))).toEqual(named("tab"));
    expect(legacyForm(shift(ctrl("z")))).toEqual(ctrl("z"));
    expect(legacyForm(ctrl("\\"))).toEqual(ctrl("4"));
    expect(legacyForm(ctrl("/"))).toEqual(ctrl("7"));
    expect(legacyForm(withCtrl(named("enter")))).toEqual(named("enter"));
    expect(legacyForm(withCtrl(named("backspace")))).toEqual(ctrl("h"));
    expect(legacyForm(alt(named("backspace")))).toEqual(alt(named("backspace")));
    const shiftLeft = shift(named("left"));
    expect(legacyForm(shiftLeft)).toEqual(shiftLeft);
  });

  test("command is ctrl where the terminal reports it", () => {
    expect(fromEvent(charKey("z", { super: true }))).toEqual(ctrl("z"));
    expect(fromEvent(charKey("Z", { super: true, shift: true }))).toEqual(shift(ctrl("z")));
  });

  test("a key press and its chord round trip", () => {
    for (const chord of [ctrl("n"), shift(ctrl("z")), char("+"), named("backTab"), shift(alt(named("left")))]) {
      expect(fromEvent(toEvent(chord))).toEqual(chord);
    }
  });
});

describe("keymap", () => {
  test("a kitty protocol terminal reaches every row with the chord as written", () => {
    for (const row of bindings()) {
      expect(same(targetSeq(row.context, modeOf(row), row.after, row.chord), row.target)).toBe(true);
    }
  });

  test("a legacy terminal reaches every row or the row says what replaces it", () => {
    for (const row of bindings()) {
      let sent: Chord;
      if (row.legacy.t === "auto") {
        sent = legacyForm(row.chord);
      } else if (row.legacy.t === "chord") {
        expect(legacyForm(row.legacy.chord)).toEqual(row.legacy.chord);
        sent = row.legacy.chord;
      } else {
        const twin = bindings().some((o) => o.context === row.context && targetEq(o.target, row.target) && o.legacy.t !== "unreachable");
        expect(twin).toBe(true);
        continue;
      }
      const first = row.after === null ? null : legacyForm(row.after);
      expect(same(targetSeq(row.context, modeOf(row), first, sent), row.target)).toBe(true);
    }
  });

  test("no chord is listed twice in a context", () => {
    for (const context of CONTEXTS) {
      const rows = bindings().filter((r) => r.context === context);
      rows.forEach((row, i) => {
        const twice = rows.slice(i + 1).some((o) => sameChord(o.after, row.after) && chordEq(o.chord, row.chord) && o.mode === row.mode);
        expect(twice).toBe(false);
      });
    }
  });

  test("a sequence never starts with a key that is bound alone", () => {
    for (const row of bindings()) {
      const first = row.after;
      if (first === null) {
        continue;
      }
      const alone = bindings().some(
        (o) =>
          o.context === row.context &&
          o.after === null &&
          chordEq(o.chord, first) &&
          (o.mode === "any" || row.mode === "any" || o.mode === row.mode),
      );
      expect(alone).toBe(false);
    }
  });
});
