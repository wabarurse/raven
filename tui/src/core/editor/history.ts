import { z } from "zod";
import { charLen } from "../rope";

export const GROUP_DELAY_MS = 500;
const MAX_STEPS = 4096;

export type Selection = { anchor: number; head: number };

export type EditKind = "type" | "backspace" | "deleteForward" | "other";

export type Change = { at: number; removed: string; inserted: string };

export type Step = { changes: Change[]; before: Selection; after: Selection; kind: EditKind; time: number };

export type Grouping = "new" | "join";

function selEq(a: Selection, b: Selection): boolean {
  return a.anchor === b.anchor && a.head === b.head;
}

function copyStep(s: Step): Step {
  return { changes: s.changes.map((c) => ({ ...c })), before: { ...s.before }, after: { ...s.after }, kind: s.kind, time: s.time };
}

export class History {
  undo: Step[] = [];
  redo: Step[] = [];
  open = false;
  explicit = false;
  group: Grouping | null = null;

  record(changes: Change[], before: Selection, after: Selection, kind: EditKind, now: number): void {
    this.redo = [];
    if (this.explicit) {
      const join = this.group === "join" && this.undo.length > 0;
      if (this.group !== null) {
        this.group = "join";
      }
      const top = this.undo[this.undo.length - 1];
      if (join && top !== undefined) {
        top.changes.push(...changes);
        top.after = { ...after };
        top.time = now;
        return;
      }
      if (this.undo.length === MAX_STEPS) {
        this.undo.shift();
      }
      this.undo.push({ changes, before: { ...before }, after: { ...after }, kind, time: now });
      return;
    }
    const top = this.undo[this.undo.length - 1];
    if (top !== undefined && this.open && kind !== "other" && top.kind === kind && selEq(top.after, before) && Math.max(0, now - top.time) <= GROUP_DELAY_MS) {
      top.changes.push(...changes);
      top.after = { ...after };
      top.time = now;
      return;
    }
    if (this.undo.length === MAX_STEPS) {
      this.undo.shift();
    }
    this.undo.push({ changes, before: { ...before }, after: { ...after }, kind, time: now });
    this.open = true;
  }

  isEmpty(): boolean {
    return this.undo.length === 0 && this.redo.length === 0;
  }

  setExplicit(on: boolean): void {
    this.explicit = on;
    this.group = null;
  }

  isExplicit(): boolean {
    return this.explicit;
  }

  beginGroup(g: Grouping): void {
    this.group = g;
  }

  endGroup(): void {
    this.group = null;
  }

  depth(): [number, number] {
    return [this.undo.length, this.redo.length];
  }

  snapshot(): History {
    const h = new History();
    h.undo = this.undo.map(copyStep);
    h.redo = this.redo.map(copyStep);
    return h;
  }

  seal(): void {
    this.open = false;
  }

  takeUndo(): Step | null {
    this.open = false;
    const step = this.undo.pop();
    if (step === undefined) {
      return null;
    }
    this.redo.push(copyStep(step));
    return step;
  }

  takeRedo(): Step | null {
    this.open = false;
    const step = this.redo.pop();
    if (step === undefined) {
      return null;
    }
    this.undo.push(copyStep(step));
    return step;
  }
}

export const FILE_STEPS = 1000;
export const FILE_BYTES = 2 * 1024 * 1024;

const FileStep = z.object({
  changes: z.array(z.object({ at: z.number().int().nonnegative(), removed: z.string(), inserted: z.string() })),
  before: z.tuple([z.number().int().nonnegative(), z.number().int().nonnegative()]),
  after: z.tuple([z.number().int().nonnegative(), z.number().int().nonnegative()]),
});

const UndoFile = z.object({
  version: z.number(),
  hash: z.string(),
  chars: z.number(),
  undo: z.array(FileStep),
  redo: z.array(FileStep),
});

const FNV_OFFSET = 0xcbf29ce484222325n;
const FNV_PRIME = 0x100000001b3n;
const MASK = (1n << 64n) - 1n;

export function textHash(text: string): string {
  let hash = FNV_OFFSET;
  for (const byte of new TextEncoder().encode(text)) {
    hash ^= BigInt(byte);
    hash = (hash * FNV_PRIME) & MASK;
  }
  return hash.toString(16).padStart(16, "0");
}

export function normalizeNewlines(text: string): string {
  return text.includes("\r") ? text.replaceAll("\r\n", "\n").replaceAll("\r", "\n") : text;
}

function toFileStep(s: Step): { changes: Change[]; before: [number, number]; after: [number, number] } {
  return {
    changes: s.changes.map((c) => ({ at: c.at, removed: c.removed, inserted: c.inserted })),
    before: [s.before.anchor, s.before.head],
    after: [s.after.anchor, s.after.head],
  };
}

function fromFileStep(s: z.infer<typeof FileStep>): Step {
  return {
    changes: s.changes.map((c) => ({ ...c })),
    before: { anchor: s.before[0], head: s.before[1] },
    after: { anchor: s.after[0], head: s.after[1] },
    kind: "other",
    time: 0,
  };
}

export class UndoHistory {
  history: History;
  text: string;

  constructor(history: History, text: string) {
    this.history = history;
    this.text = text;
  }

  isEmpty(): boolean {
    return this.history.isEmpty();
  }

  toFile(): Uint8Array | null {
    if (this.history.isEmpty()) {
      return null;
    }
    const undo = this.history.undo;
    const redo = this.history.redo;
    let skip = Math.max(0, undo.length - FILE_STEPS);
    const redoKeep = Math.min(redo.length, Math.max(0, FILE_STEPS - (undo.length - skip)));
    const hash = textHash(this.text);
    const chars = charLen(this.text);
    for (;;) {
      const file = {
        version: 1,
        hash,
        chars,
        undo: undo.slice(skip).map(toFileStep),
        redo: redo.slice(redo.length - redoKeep).map(toFileStep),
      };
      const bytes = new TextEncoder().encode(JSON.stringify(file));
      if (bytes.length <= FILE_BYTES || skip >= undo.length) {
        return bytes.length <= FILE_BYTES ? bytes : null;
      }
      skip += Math.ceil((undo.length - skip) / 4);
    }
  }

  static fromFile(bytes: Uint8Array, textIn: string): UndoHistory | null {
    let raw: unknown;
    try {
      raw = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
    } catch {
      return null;
    }
    const parsed = UndoFile.safeParse(raw);
    if (!parsed.success) {
      return null;
    }
    const file = parsed.data;
    const text = normalizeNewlines(textIn);
    if (file.version !== 1 || file.hash !== textHash(text) || file.chars !== charLen(text)) {
      return null;
    }
    const history = new History();
    history.undo = file.undo.map(fromFileStep);
    history.redo = file.redo.map(fromFileStep);
    return new UndoHistory(history, text);
  }

  depth(): [number, number] {
    return this.history.depth();
  }
}
