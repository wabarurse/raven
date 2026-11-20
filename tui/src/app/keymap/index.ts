import type { KeyEvent } from "../keys";
import { chordEq, fromEvent, legacyForm, sameChord, type Chord } from "./chord";
import { ATTACH } from "./tables3";
import { EDITOR, GLOBAL, LIST } from "./tables1";
import { GRAPH, HNOTE, LINKS, REFINE } from "./tables2";
import type { Binding, Context, KeyMode } from "./types";

export * from "./types";
export * from "./chord";

const ALL: readonly Binding[] = [...GLOBAL, ...LIST, ...EDITOR, ...REFINE, ...GRAPH, ...LINKS, ...ATTACH, ...HNOTE];

export function bindings(): readonly Binding[] {
  return ALL;
}

export type Resolved = { t: "row"; row: Binding } | { t: "pending"; chord: Chord } | { t: "none" };

function matches(row: Binding, chord: Chord): boolean {
  return chordEq(row.chord, chord) || (row.legacy.t === "chord" && chordEq(row.legacy.chord, chord));
}

function inMode(row: Binding, mode: KeyMode): boolean {
  return row.mode === "any" || row.mode === mode;
}

function find(rows: readonly Binding[], chord: Chord): Binding | undefined {
  return rows.find((row) => matches(row, chord)) ?? rows.find((row) => row.legacy.t === "auto" && chordEq(legacyForm(row.chord), chord));
}

export function resolveIn(contexts: readonly Context[], mode: KeyMode, pending: Chord | null, ev: KeyEvent): Resolved {
  const chord = fromEvent(ev);
  for (const context of contexts) {
    const rows = ALL.filter((row) => row.context === context && sameChord(row.after, pending) && inMode(row, mode));
    const found = find(rows, chord);
    if (found !== undefined) {
      return { t: "row", row: found };
    }
    const starts =
      pending === null &&
      ALL.some((row) => row.context === context && row.after !== null && chordEq(row.after, chord) && inMode(row, mode));
    if (starts) {
      return { t: "pending", chord };
    }
  }
  return { t: "none" };
}

export function resolve(contexts: readonly Context[], ev: KeyEvent): Binding | null {
  const chord = fromEvent(ev);
  for (const context of contexts) {
    const rows = ALL.filter((row) => row.context === context && row.after === null);
    const found = find(rows, chord);
    if (found !== undefined) {
      return found;
    }
  }
  return null;
}
