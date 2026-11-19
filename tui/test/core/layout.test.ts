import { expect, test } from "bun:test";
import { listPrefixLen, spans } from "../../src/core/editor/inline";
import { Layout, type Form } from "../../src/core/editor/layout";
import { emptyCarry, scanLine } from "../../src/core/editor/scan";
import { colOf, display, offsetAtCol, rowStr, rowWidth, wrapLine, wrapLineHanging } from "../../src/core/editor/wrap";

function build(text: string, form: Form, width: number): Layout {
  const r = scanLine(text, emptyCarry());
  const sp = spans(text, r.kind, r.depth, false);
  const prefix = r.kind.t === "listItem" || r.kind.t === "task" ? listPrefixLen(text) : 0;
  return Layout.build(text, { kind: r.kind, spans: sp, prefix, lang: null, links: [], embedRows: 0, scale: 1 }, form, width);
}

function rows(l: Layout): string[] {
  return l.rows.map((_, i) => l.rowText(i));
}

function wrapped(text: string, width: number): string[] {
  return wrapLine(text, width).map((r) => rowStr(text, r));
}

test("wrap: short lines, breaks after whitespace, long words, hanging", () => {
  expect(wrapLine("", 10)).toEqual([{ start: 0, end: 0 }]);
  expect(wrapped("hello", 10)).toEqual(["hello"]);
  expect(wrapped("0123456789", 10)).toEqual(["0123456789"]);
  expect(wrapped("the quick brown fox", 10)).toEqual(["the quick ", "brown fox"]);
  expect(wrapped("aaaa bbbb cccc", 9)).toEqual(["aaaa bbbb ", "cccc"]);
  expect(wrapped("aaaa bbbb cccc", 8)).toEqual(["aaaa ", "bbbb ", "cccc"]);
  expect(wrapped("abcdefghij", 4)).toEqual(["abcd", "efgh", "ij"]);
  expect(wrapped("ab cdefghijkl", 4)).toEqual(["ab ", "cdef", "ghij", "kl"]);
  const text = "- one two three four five six";
  expect(wrapLineHanging(text, 12, 2).map((r) => rowStr(text, r))).toEqual(["- one two ", "three four ", "five six"]);
  expect(wrapLineHanging("abcdef", 3, 3).length).toBe(4);
  expect(wrapped("日本語のテキスト", 6)).toEqual(["日本語", "のテキ", "スト"]);
});

test("wrap: rows cover the line exactly once", () => {
  for (const text of ["", "a", "one two  three   four", "日本語のテキストを折り返す", "tab\tseparated\tcells here", "e\u{301}e\u{301}e\u{301} x"]) {
    for (let width = 1; width < 12; width++) {
      const w = wrapLine(text, width);
      expect(w[0]?.start).toBe(0);
      expect(w[w.length - 1]?.end).toBe(Array.from(text).length);
      for (let i = 1; i < w.length; i++) {
        expect(w[i - 1]?.end).toBe(w[i]?.start ?? -1);
      }
    }
  }
});

test("wrap: columns round trip and tabs expand", () => {
  const e = "e\u{301}x";
  const r0 = wrapLine(e, 10)[0] ?? { start: 0, end: 0 };
  expect(rowWidth(e, r0)).toBe(2);
  expect(colOf(e, r0, 2)).toBe(1);
  expect(offsetAtCol(e, r0, 1)).toBe(2);
  const t = "a\tb";
  const row = wrapLine(t, 20)[0] ?? { start: 0, end: 0 };
  expect(display(t, row)).toBe("a   b");
  expect(colOf(t, row, 2)).toBe(4);
  expect(offsetAtCol(t, row, 4)).toBe(2);
  expect(offsetAtCol(t, row, 2)).toBe(1);
  expect(offsetAtCol(t, row, 99)).toBe(3);
  const wide = "日本";
  const wr = wrapLine(wide, 20)[0] ?? { start: 0, end: 0 };
  expect([offsetAtCol(wide, wr, 0), offsetAtCol(wide, wr, 1), offsetAtCol(wide, wr, 2)]).toEqual([0, 1, 1]);
});

test("the three forms of one line", () => {
  const text = "- [ ] buy **milk**";
  expect(rows(build(text, "source", 40))).toEqual(["- [ ] buy **milk**"]);
  expect(rows(build(text, "revealed", 40))).toEqual(["- ☐ buy **milk**"]);
  expect(rows(build(text, "rendered", 40))).toEqual(["☐ buy milk"]);
  expect(build(text, "revealed", 40).atomic).toEqual([2, 5]);
  expect(build(text, "source", 40).atomic).toBeNull();
});

test("columns and offsets agree across hidden markers", () => {
  const l = build("a **bold** z", "rendered", 40);
  expect(rows(l)).toEqual(["a bold z"]);
  expect(Array.from({ length: 13 }, (_, at) => l.colOf(0, at))).toEqual([0, 1, 2, 2, 2, 3, 4, 5, 6, 6, 6, 7, 8]);
  expect(Array.from({ length: 9 }, (_, col) => l.offsetAt(0, col)[0])).toEqual([0, 1, 4, 5, 6, 7, 10, 11, 12]);
  for (let col = 0; col < 8; col++) {
    expect(l.colOf(0, l.offsetAt(0, col)[0])).toBe(col);
  }
});

test("a click past hidden closing markers is the end of the line", () => {
  const l = build("say **this**", "rendered", 40);
  expect(rows(l)).toEqual(["say this"]);
  expect(l.offsetAt(0, 7)[0]).toBe(9);
  expect(l.offsetAt(0, 8)[0]).toBe(12);
  expect(l.offsetAt(0, 30)[0]).toBe(12);
  const h = build("## Title", "rendered", 40);
  expect(h.offsetAt(0, 0)[0]).toBe(3);
  expect(h.rowFirst(0)).toBe(3);
  expect(h.colOf(0, 0)).toBe(0);
});

test("units take one step and wide characters split at their middle", () => {
  const l = build("1. [x] 日本", "rendered", 40);
  expect(rows(l)).toEqual(["1. ☑ 日本"]);
  expect(l.offsetAt(0, 0)[0]).toBe(0);
  expect(l.offsetAt(0, 3)[0]).toBe(3);
  expect(l.offsetAt(0, 3)[1]?.glyph).toEqual({ t: "checkbox", checked: true });
  expect([l.offsetAt(0, 4)[0], l.offsetAt(0, 5)[0], l.offsetAt(0, 6)[0]]).toEqual([6, 7, 8]);
  expect([l.colOf(0, 8), l.colOf(0, 9), l.colOf(0, 4), l.colOf(0, 6)]).toEqual([7, 9, 3, 4]);
  const b = build("- 日本", "rendered", 40);
  expect([rows(b), b.offsetAt(0, 0)[0], b.offsetAt(0, 1)[0]]).toEqual([["• 日本"], 0, 1]);
  const t = build("- [ ] x", "rendered", 40);
  expect([rows(t), t.offsetAt(0, 0)[0], t.offsetAt(0, 1)[0]]).toEqual([["☐ x"], 2, 5]);
});

test("tabs are units that reach the next stop", () => {
  const l = build("a\tb", "source", 40);
  expect(rows(l)).toEqual(["a   b"]);
  expect(l.colOf(0, 2)).toBe(4);
  expect([1, 2, 3, 4].map((c) => l.offsetAt(0, c)[0])).toEqual([1, 1, 2, 2]);
});

test("wrapped rows of a list item hang under its text", () => {
  const text = "  - [ ] one two three four five six seven";
  const l = build(text, "rendered", 20);
  expect(rows(l)).toEqual(["  ☐ one two three ", "    four five six ", "    seven"]);
  expect(l.rows[1]?.lead).toBe(4);
  expect(rows(build(text, "source", 20))).toEqual(["  - [ ] one two ", "        three four ", "        five six ", "        seven"]);
  const four = text.indexOf("four");
  expect(l.rowOf(four, false)).toBe(1);
  expect(l.colOf(1, four)).toBe(4);
  expect(l.offsetAt(1, 4)[0]).toBe(four);
  expect(l.offsetAt(1, 0)[0]).toBe(four);
  expect(rows(build("one two three four", "rendered", 10))).toEqual(["one two ", "three four"]);
});

test("rows cover the line and boundaries stick as asked", () => {
  const text = "alpha **beta** gamma delta epsilon";
  for (const form of ["source", "revealed", "rendered"] as const satisfies readonly Form[]) {
    for (let width = 4; width < 30; width++) {
      const l = build(text, form, width);
      expect(l.rows[0]?.start).toBe(0);
      expect(l.rows[l.rows.length - 1]?.end).toBe(l.len);
      for (let row = 1; row < l.rows.length; row++) {
        expect(l.rows[row - 1]?.end).toBe(l.rows[row]?.start ?? -1);
        const at = l.rows[row]?.start ?? 0;
        expect(l.rowOf(at, false)).toBe(row);
        expect(l.rowOf(at, true)).toBe(row - 1);
      }
    }
  }
});

test("a first-level heading has a rule row the caret skips", () => {
  const l = build("# Title", "rendered", 40);
  expect(l.rows.length).toBe(2);
  expect(l.rows[1]?.virt).toBe(true);
  expect(l.rowOf(7, false)).toBe(0);
  expect(l.offsetAt(1, 3)[0]).toBe(7);
  expect(build("# Title", "source", 40).rows.length).toBe(1);
  expect(build("## Title", "rendered", 40).rows.length).toBe(1);
});

test("rules and fences fill their row", () => {
  expect(build("---", "rendered", 40).fill).toBe("rule");
  expect(build("---", "revealed", 40).fill).toBe("none");
  expect(rows(build("---", "revealed", 40))).toEqual(["---"]);
  const f = build("```rust", "rendered", 40);
  expect([f.fill, rows(f)]).toEqual(["code", [""]]);
});
