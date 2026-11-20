import { resolveIn, toEvent, type Binding, type Chord, type Context, type KeyMode, type Target } from "../../src/app/keymap";

export function stack(context: Context): Context[] {
  return context === "global" ? ["global"] : [context, "global"];
}

export function modeOf(row: Binding): KeyMode {
  return row.mode === "any" ? "normal" : row.mode;
}

export function targetSeq(context: Context, mode: KeyMode, first: Chord | null, chord: Chord): Target | null {
  let pending: Chord | null = null;
  if (first !== null) {
    const r = resolveIn(stack(context), mode, null, toEvent(first));
    if (r.t !== "pending") {
      return null;
    }
    pending = r.chord;
  }
  const r = resolveIn(stack(context), mode, pending, toEvent(chord));
  return r.t === "row" ? r.row.target : null;
}

