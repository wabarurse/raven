import { Rope, charLen } from "../rope";

export type Edit = { at: number; remove: number; insert: string };

export function edit(at: number, remove: number, insert: string): Edit {
  return { at, remove, insert };
}

export type Group = "new" | "join";

export type Transaction = { edits: Edit[]; group: Group; cursor: number };

export type Change = { at: number; removed: string; inserted: string };

export type Undone = { changes: Change[]; cursor: number };

export type Buffer = {
  rope(): Rope;
  apply(tx: Transaction): void;
  undo(): Undone | null;
  redo(): Undone | null;
};

export const MAX_STEPS = 1000;

type Step = { changes: Change[]; cursor: number };

export class TextBuffer implements Buffer {
  private readonly doc: Rope;
  private undoSteps: Step[] = [];
  private redoSteps: Step[] = [];

  constructor(text: string) {
    this.doc = new Rope(text);
  }

  text(): string {
    return this.doc.toString();
  }

  undoDepth(): number {
    return this.undoSteps.length;
  }

  redoDepth(): number {
    return this.redoSteps.length;
  }

  rope(): Rope {
    return this.doc;
  }

  private splice(at: number, remove: number, insert: string): string {
    return this.doc.splice(at, remove, insert);
  }

  apply(tx: Transaction): void {
    const changes: Change[] = [];
    for (const e of tx.edits) {
      const removed = this.splice(e.at, e.remove, e.insert);
      if (removed === "" && e.insert === "") {
        continue;
      }
      changes.push({ at: e.at, removed, inserted: e.insert });
    }
    this.redoSteps = [];
    const last = this.undoSteps[this.undoSteps.length - 1];
    if (tx.group === "join" && last !== undefined) {
      last.changes.push(...changes);
    } else {
      if (this.undoSteps.length === MAX_STEPS) {
        this.undoSteps.shift();
      }
      this.undoSteps.push({ changes, cursor: tx.cursor });
    }
  }

  undo(): Undone | null {
    const step = this.undoSteps.pop();
    if (step === undefined) {
      return null;
    }
    for (let i = step.changes.length - 1; i >= 0; i--) {
      const change = step.changes[i];
      if (change !== undefined) {
        this.splice(change.at, charLen(change.inserted), change.removed);
      }
    }
    this.redoSteps.push(step);
    return { changes: [...step.changes], cursor: step.cursor };
  }

  redo(): Undone | null {
    const step = this.redoSteps.pop();
    if (step === undefined) {
      return null;
    }
    for (const change of step.changes) {
      this.splice(change.at, charLen(change.removed), change.inserted);
    }
    this.undoSteps.push(step);
    return { changes: [...step.changes], cursor: step.cursor };
  }
}
