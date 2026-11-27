import { expect, test } from "bun:test";
import { advance, click, draw, key, mouse, open, paste, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cursorCell, editorRows, modeName, textArea } from "../kit/look";

const BODY = "hello world\nab\n\nlonger line here\nend";
const WRAPPED = Array.from({ length: 40 }, (_, i) => `w${i}`).join(" ");

const note = (body: string, width = 120): Harness => {
  const h = Harness.withNotes(width, 40, [["n", body]]);
  open(h, "n");
  return h;
};

const at = (h: Harness): [number, number] => {
  const c = h.app.vim.engine.getCursor();
  return [c.line, c.col];
};

const under = (h: Harness): string => {
  const [x, y] = cursorCell(h);
  return draw(h).buffer.cell(x, y)?.symbol ?? "";
};

const restOfRow = (h: Harness): string => {
  const [x, y] = cursorCell(h);
  const buffer = draw(h).buffer;
  const a = textArea(h);
  let out = "";
  for (let c = x + 1; c < a.x + a.width; c++) {
    out += buffer.cell(c, y)?.symbol ?? "";
  }
  return out.trim();
};

const onLast = (h: Harness, line: number, last: string): void => {
  expect(modeName(h)).toBe("NORMAL");
  const len = h.app.note?.editor.rope().lineLen(line) ?? 0;
  expect(at(h)).toEqual([line, Math.max(0, len - 1)]);
  expect(under(h)).toBe(last);
  expect(restOfRow(h)).toBe("");
};

test("l, the right arrow and $ stop on the last character", () => {
  const h = note(BODY);
  vim(h, "$");
  onLast(h, 0, "d");
  vim(h, "l");
  onLast(h, 0, "d");
  key(h, "right");
  onLast(h, 0, "d");
  vim(h, "0");
  vim(h, "20l");
  onLast(h, 0, "d");
  key(h, "end");
  onLast(h, 0, "d");
});

test("esc from insert steps back onto the last character", () => {
  const h = note(BODY);
  vim(h, "A!<Esc>");
  onLast(h, 0, "!");
  vim(h, "jA");
  expect(at(h)).toEqual([1, 2]);
  key(h, "esc");
  onLast(h, 1, "b");
  vim(h, "jo");
  expect(modeName(h)).toBe("INSERT");
  key(h, "esc");
  expect(at(h)).toEqual([3, 0]);
});

test("j and k keep the wanted column but clamp onto shorter lines", () => {
  const h = note(BODY);
  vim(h, "$");
  vim(h, "j");
  onLast(h, 1, "b");
  vim(h, "j");
  expect(at(h)).toEqual([2, 0]);
  vim(h, "j");
  expect(at(h)).toEqual([3, 10]);
  vim(h, "j");
  onLast(h, 4, "d");
  vim(h, "kkkk");
  onLast(h, 0, "d");
  key(h, "down");
  onLast(h, 1, "b");
  key(h, "up");
  onLast(h, 0, "d");
});

test("a click past the end of a line lands on its last character", () => {
  const h = note(BODY);
  const a = textArea(h);
  click(h, a.x + 60, a.y);
  onLast(h, 0, "d");
  advance(h, 1000);
  click(h, a.x + 60, a.y + 1);
  onLast(h, 1, "b");
  advance(h, 1000);
  click(h, a.x + 60, a.y + 2);
  expect(at(h)).toEqual([2, 0]);
});

test("a click past the end of a wrapped row lands on that row's last character", () => {
  const h = note(`${WRAPPED}\nshort`, 60);
  const a = textArea(h);
  const first = editorRows(h)[0] ?? "";
  expect(first.length).toBeLessThan(a.width);
  click(h, a.x + a.width - 1, a.y);
  expect(modeName(h)).toBe("NORMAL");
  expect(at(h)).toEqual([0, first.length - 1]);
  const [x, y] = cursorCell(h);
  expect([x - a.x, y - a.y]).toEqual([first.length - 1, 0]);
  vim(h, "l");
  expect(cursorCell(h)).toEqual([a.x, a.y + 1]);
});

test("esc from insert at the end of a wrapped row stays on that row", () => {
  const h = note(`${WRAPPED}\nshort`, 60);
  const a = textArea(h);
  const first = editorRows(h)[0] ?? "";
  vim(h, "i");
  click(h, a.x + a.width - 1, a.y);
  expect(modeName(h)).toBe("INSERT");
  expect(cursorCell(h)).toEqual([a.x + first.length, a.y]);
  key(h, "esc");
  expect(at(h)).toEqual([0, first.length - 1]);
  expect(cursorCell(h)).toEqual([a.x + first.length - 1, a.y]);
});

test("undo and redo put the cursor on a character", () => {
  const h = note(BODY);
  vim(h, "A tail<Esc>");
  vim(h, "u");
  expect(modeName(h)).toBe("NORMAL");
  const [line, col] = at(h);
  const len = h.app.note?.editor.rope().lineLen(line) ?? 0;
  expect(col).toBeLessThanOrEqual(Math.max(0, len - 1));
  vim(h, "<C-r>");
  expect(at(h)).toEqual([0, 11]);
  vim(h, "$");
  onLast(h, 0, "l");
});

test("x at the end and D leave the cursor on the new last character", () => {
  const h = note(BODY);
  vim(h, "$x");
  onLast(h, 0, "l");
  vim(h, "0wD");
  onLast(h, 0, " ");
  vim(h, "j$x");
  onLast(h, 1, "a");
  vim(h, "x");
  expect(at(h)).toEqual([1, 0]);
});

test("paste and search jumps stay on characters", () => {
  const h = note(BODY);
  vim(h, "jyl$p");
  onLast(h, 1, "a");
  vim(h, "gg$p");
  onLast(h, 0, "a");
  vim(h, "/here<CR>");
  expect(at(h)).toEqual([3, 12]);
  vim(h, "$");
  onLast(h, 3, "e");
  vim(h, "gg");
  vim(h, "A ");
  paste(h, "pasted");
  key(h, "esc");
  onLast(h, 0, "d");
});

test("visual mode follows vim: $ reaches the line end and esc steps back", () => {
  const h = note(BODY);
  vim(h, "v$");
  expect(modeName(h)).toBe("VISUAL");
  expect(at(h)).toEqual([0, 11]);
  vim(h, "y");
  expect(h.copied).toEqual(["hello world\n"]);
  vim(h, "$vl<Esc>");
  onLast(h, 0, "d");
});

test("the wheel keeps the normal cursor on a character", () => {
  const body = Array.from({ length: 200 }, (_, i) => (i % 2 === 0 ? `line ${i + 1} is long enough\n` : "x\n")).join("");
  const h = note(body, 80);
  const a = textArea(h);
  vim(h, "$");
  for (let i = 0; i < 6; i++) {
    mouse(h, { t: "scrollDown" }, a.x + 2, a.y + 2);
    const [line, col] = at(h);
    const len = h.app.note?.editor.rope().lineLen(line) ?? 0;
    expect(col).toBeLessThanOrEqual(Math.max(0, len - 1));
    expect(restOfRow(h)).toBe("");
  }
});

test("j and k across wrapped rows never stop past a row's last character", () => {
  const h = note(`${WRAPPED}\nshort`, 60);
  const a = textArea(h);
  const rows = editorRows(h);
  const first = rows[0] ?? "";
  const second = rows[1] ?? "";
  vim(h, `0${first.length + second.length - 1}l`);
  expect(cursorCell(h)).toEqual([a.x + second.length - 1, a.y + 1]);
  vim(h, "k");
  expect(at(h)).toEqual([0, first.length - 1]);
  expect(cursorCell(h)).toEqual([a.x + first.length - 1, a.y]);
  vim(h, "j");
  expect(cursorCell(h)).toEqual([a.x + second.length - 1, a.y + 1]);
});
