import { Rope, charLen } from "../rope";
import type { Change, Undone } from "./buffer";
import { Doc, pos, type Pos } from "./doc";

type Entry = { top: number; oldsize: number; newsize: number };

function newlines(s: string): number {
  let n = 0;
  for (const c of s) {
    if (c === "\n") {
      n++;
    }
  }
  return n;
}

function entry(rope: Rope, at: number, now: string, then: string): Entry {
  const doc = new Doc(rope);
  const p = doc.pos(at);
  const whole = p.col === 0 && (now === "" || now.endsWith("\n")) && (then === "" || then.endsWith("\n"));
  if (whole) {
    return { top: p.line, oldsize: newlines(now), newsize: newlines(then) };
  }
  return { top: p.line, oldsize: newlines(now) + 1, newsize: newlines(then) + 1 };
}

function replace(rope: Rope, at: number, remove: number, insert: string): void {
  rope.splice(at, remove, insert);
}

const NONE = Number.MAX_SAFE_INTEGER;

export function cursorAfter(rope: Rope, undone: Undone, undo: boolean, before: Pos, startofline: boolean): Pos {
  const text = rope.clone();
  const changes: Change[] = [...undone.changes];
  if (undo) {
    for (const c of changes) {
      replace(text, c.at, charLen(c.removed), c.inserted);
    }
  } else {
    for (let i = changes.length - 1; i >= 0; i--) {
      const c = changes[i];
      if (c !== undefined) {
        replace(text, c.at, charLen(c.inserted), c.removed);
      }
    }
  }
  const beforeStep = text.clone();
  if (undo) {
    for (let i = changes.length - 1; i >= 0; i--) {
      const c = changes[i];
      if (c !== undefined) {
        replace(beforeStep, c.at, charLen(c.inserted), c.removed);
      }
    }
  }
  const up = new Doc(beforeStep).pos(undone.cursor);
  const uh: [number, number] = [up.line + 1, up.col];

  let newlnum = NONE;
  let cur: [number, number] = [before.line + 1, before.col];
  const order = undo ? [...changes].reverse() : changes;
  const count = order.length;
  order.forEach((c, k) => {
    const now = undo ? c.inserted : c.removed;
    const then = undo ? c.removed : c.inserted;
    const e = entry(text, c.at, now, then);
    if (e.top < newlnum) {
      const lnum = uh[0];
      if (lnum >= e.top && lnum <= e.top + e.newsize + 1) {
        cur = [uh[0], uh[1]];
        newlnum = lnum - 1;
      } else {
        const doc = new Doc(text);
        const after = text.clone();
        replace(after, c.at, charLen(now), then);
        const adoc = new Doc(after);
        let i = 0;
        while (i < e.newsize && i < e.oldsize) {
          const l = e.top + i;
          if (l >= doc.lines() || l >= adoc.lines() || doc.line(l) !== adoc.line(l)) {
            break;
          }
          i += 1;
        }
        if (i === e.newsize && newlnum === NONE && k + 1 === count) {
          newlnum = e.top;
          cur[0] = newlnum + 1;
        } else if (i < e.newsize) {
          newlnum = e.top + i;
          cur[0] = newlnum + 1;
        }
      }
    }
    replace(text, c.at, charLen(now), then);
  });
  const doc = new Doc(rope);
  const lineCount = doc.lines();
  if (cur[0] > lineCount) {
    cur[0] = lineCount;
  }
  if (uh[0] + 1 === cur[0] && cur[0] > 1) {
    cur[0] -= 1;
  }
  const line = cur[0] - 1;
  let col: number;
  if (uh[0] === cur[0]) {
    col = uh[1];
  } else if (startofline) {
    const first = doc.firstNonBlank(line);
    const len = doc.len(line);
    col = first >= len && len > 0 ? len - 1 : first;
  } else {
    col = cur[1];
  }
  return pos(line, Math.min(col, doc.len(line)));
}
