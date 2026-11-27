import { expect, test } from "bun:test";
import { Editor } from "../../src/core/editor/editor";
import { GROUP_DELAY_MS } from "../../src/core/editor/history";
import { emptyCarry, kindEq, scanLine, type Carry } from "../../src/core/editor/scan";
import type { Action, Motion } from "../../src/core/editor/types";
import { wordCount } from "../../src/core/text";

function editor(text: string, width: number, height: number): Editor {
  const e = new Editor(text);
  e.setMode("source");
  e.setViewport(width, height);
  return e;
}

function typeStr(e: Editor, text: string, now: number): void {
  for (const c of text) {
    e.applyAction(c === "\n" ? { t: "newline" } : { t: "insert", c }, now);
  }
}

function mv(e: Editor, motion: Motion): void {
  e.applyAction({ t: "move", motion, extend: false }, 0);
}

function assertConsistent(e: Editor): void {
  const content = e.text();
  expect(e.lines.length).toBe(e.rope().lenLines());
  expect(e.layouts.length).toBe(e.lines.length);
  expect(e.code.length).toBe(e.lines.length);
  expect(e.wordCount()).toBe(wordCount(content));
  expect(e.utf16Len()).toBe(content.length);
  let carry: Carry = emptyCarry();
  content.split("\n").forEach((line, index) => {
    const r = scanLine(line, carry);
    const mine = e.record(index);
    expect(kindEq(mine.kind, r.kind) && mine.depth === r.depth && mine.words === r.words && mine.table === r.table).toBe(true);
    carry = r.carry;
  });
  expect(e.selection().head <= e.lenChars() && e.selection().anchor <= e.lenChars()).toBe(true);
}

test("typing builds the document and counts words", () => {
  const e = editor("", 40, 10);
  typeStr(e, "# Title\n\nhello  world", 0);
  expect(e.text()).toBe("# Title\n\nhello  world");
  expect(e.wordCount()).toBe(4);
  expect(e.utf16Len()).toBe(21);
  expect(e.lineKind(0)).toEqual({ t: "heading", level: 1 });
  expect(e.lineKind(1)).toEqual({ t: "blank" });
  expect(e.lineKind(2)).toEqual({ t: "paragraph" });
  assertConsistent(e);
});

test("line breaks are normalised on load and paste", () => {
  const e = editor("a\r\nb\rc", 40, 10);
  expect(e.text()).toBe("a\nb\nc");
  mv(e, "docEnd");
  expect(e.applyAction({ t: "paste", text: "\r\nd\re" }, 0).changed).toBe(true);
  expect(e.text()).toBe("a\nb\nc\nd\ne");
  expect(e.lineCount()).toBe(5);
  assertConsistent(e);
});

test("a burst of typing is one undo step and a pause starts another", () => {
  const e = editor("", 40, 10);
  typeStr(e, "abc", 0);
  typeStr(e, "def", GROUP_DELAY_MS + 1);
  expect(e.text()).toBe("abcdef");
  e.applyAction({ t: "undo" }, 2000);
  expect(e.text()).toBe("abc");
  expect(e.selection().head).toBe(3);
  e.applyAction({ t: "undo" }, 2000);
  expect(e.text()).toBe("");
  e.applyAction({ t: "undo" }, 2000);
  e.applyAction({ t: "redo" }, 2000);
  e.applyAction({ t: "redo" }, 2000);
  expect(e.text()).toBe("abcdef");
  expect(e.selection().head).toBe(6);
  assertConsistent(e);
});

test("a history moves to a fresh editor on the same text and only there", () => {
  let e = editor("", 40, 10);
  typeStr(e, "one", 0);
  typeStr(e, " two", GROUP_DELAY_MS + 1);
  e.applyAction({ t: "undo" }, 2000);
  const taken = e.takeHistory();
  expect(taken.isEmpty()).toBe(false);
  const back = editor("one", 40, 10);
  expect(back.adoptHistory(taken)).toBe(true);
  back.applyAction({ t: "redo" }, 3000);
  expect(back.text()).toBe("one two");
  back.applyAction({ t: "undo" }, 3000);
  back.applyAction({ t: "undo" }, 3000);
  expect(back.text()).toBe("");
  e = editor("", 40, 10);
  typeStr(e, "mine", 0);
  const pulled = editor("theirs", 40, 10);
  expect(pulled.adoptHistory(e.takeHistory())).toBe(false);
  pulled.applyAction({ t: "undo" }, 0);
  expect(pulled.text()).toBe("theirs");
});

test("random edits keep every cache consistent and undo restores the start", () => {
  const start = "# heading\n\n- [ ] task one\n```\ncode\n```\nsome plain text here\n";
  const e = editor(start, 24, 6);
  let seed = 0x2545f4914f6cdd1dn;
  const mask = (1n << 64n) - 1n;
  const next = (bound: number): number => {
    seed ^= (seed << 13n) & mask;
    seed ^= seed >> 7n;
    seed ^= (seed << 17n) & mask;
    return Number(seed % BigInt(bound));
  };
  const motions: Motion[] = ["left", "right", "up", "down", "wordLeft", "wordRight", "lineStart", "lineEnd", "pageUp", "pageDown", "docStart", "docEnd"];
  const pieces = ["a", " ", "\n", "```\n", "- ", "#", "日本", "\t", "x y z", "(", '"', "é"];
  const pick = <T>(xs: readonly T[], at: number, fallback: T): T => xs[at] ?? fallback;
  for (let step = 0; step < 3000; step++) {
    let action: Action;
    const r = next(14);
    if (r <= 3) {
      action = { t: "paste", text: pick(pieces, next(pieces.length), "a") };
    } else if (r === 4) {
      action = { t: "insert", c: Array.from(pick(pieces, next(pieces.length), "a"))[0] ?? "a" };
    } else if (r === 5) {
      action = { t: "backspace" };
    } else if (r === 6) {
      action = { t: "delete" };
    } else if (r === 7) {
      action = { t: "newline" };
    } else if (r === 8) {
      const list: Action[] = [{ t: "indent" }, { t: "outdent" }, { t: "backspaceWord" }, { t: "deleteWord" }, { t: "cut" }];
      action = pick(list, next(5), { t: "indent" });
    } else if (r === 9) {
      action = next(2) === 0 ? { t: "undo" } : { t: "redo" };
    } else if (r === 10) {
      action = { t: "click", x: next(24), y: next(6), count: 1 + next(3), extend: next(2) === 0 };
    } else if (r === 11) {
      action = { t: "drag", x: next(24), y: next(9) - 1 };
    } else if (r === 12) {
      action = { t: "scroll", rows: next(7) - 3 };
    } else {
      action = { t: "move", motion: pick(motions, next(motions.length), "left"), extend: next(3) === 0 };
    }
    e.applyAction(action, step * 100);
    if (step % 50 === 0) {
      assertConsistent(e);
    }
    const view = e.view();
    expect(view.rows.length).toBeLessThanOrEqual(6);
    if (view.cursor !== null) {
      expect(view.cursor[0] < 24 && view.cursor[1] < 6).toBe(true);
    }
  }
  assertConsistent(e);
  for (let i = 0; i < 4000; i++) {
    e.applyAction({ t: "undo" }, 0);
  }
  expect(e.text()).toBe(start);
  assertConsistent(e);
});

test("a click past the end of a wrapped row sticks to that row until the stick is dropped", () => {
  const e = editor("abcdefghij", 6, 4);
  const rows = e.view().rows.length;
  expect(rows).toBeGreaterThan(1);
  e.applyAction({ t: "click", x: 5, y: 0, count: 1, extend: false }, 0);
  const head = e.selection().head;
  expect(e.stuckAtWrap()).toBe(true);
  expect(e.view().cursor?.[1]).toBe(0);
  e.dropWrapStick();
  expect(e.stuckAtWrap()).toBe(false);
  expect(e.selection().head).toBe(head);
  expect(e.view().cursor).toEqual([0, 1]);
  e.applyAction({ t: "click", x: 1, y: 0, count: 1, extend: false }, 0);
  expect(e.stuckAtWrap()).toBe(false);
});
