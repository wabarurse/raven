import { viewRowVirtual } from "../../src/core/editor/core";
import { cellRanges } from "../../src/core/tables";
import { COMMAND_ROW } from "../../src/app/screens/ids";
import { click, draw, key, mouse } from "./drive";
import type { Harness } from "./harness";
import { editorRows, textArea } from "./look";

export function cell(h: Harness, row: number, column: number): [number, number] {
  draw(h);
  const area = textArea(h);
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  const lines: number[] = [];
  const rows = open.editor.view().rows;
  for (let y = 0; y < rows.length; y++) {
    const shown = rows[y];
    if (shown === undefined || viewRowVirtual(shown) || shown.layout.cells.length === 0 || lines[lines.length - 1] === shown.line) {
      continue;
    }
    lines.push(shown.line);
    if (lines.length === row + 1) {
      return [area.x + (shown.layout.cells[column]?.x ?? 0), area.y + y];
    }
  }
  throw new Error(`row ${String(row)} of the table is not on screen`);
}

export function clickCell(h: Harness, row: number, column: number): void {
  const [x, y] = cell(h, row, column);
  click(h, x, y);
}

export function cursorCell(h: Harness): [number, number] | null {
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  const rope = open.editor.rope();
  const at = h.app.vim.engine.cursorOffset(open.editor);
  const line = rope.charToLine(at);
  const text = (l: number): string => rope.line(l).replace(/\n$/u, "");
  if (!text(line).trimStart().startsWith("|")) {
    return null;
  }
  let first = line;
  while (first > 0 && text(first - 1).trimStart().startsWith("|")) {
    first -= 1;
  }
  const r = line - first;
  if (r === 1) {
    return null;
  }
  const row = r === 0 ? 0 : r - 1;
  const source = text(line);
  const col = [...source].slice(0, at - rope.lineToChar(line)).join("").length;
  const ranges = cellRanges(source);
  let column = 0;
  ranges.forEach((range, i) => {
    if (range.start <= col) {
      column = i;
    }
  });
  return [row, column];
}

export function tableRows(h: Harness): number {
  return editorRows(h).filter((r) => r.startsWith("\u2502")).length;
}

export function rightClick(h: Harness, row: number, column: number): void {
  const [x, y] = cell(h, row, column);
  mouse(h, { t: "down", button: "right" }, x, y);
  mouse(h, { t: "up", button: "right" }, x, y);
}

export function menuItems(h: Harness): string[] {
  const menu = h.app.note === null ? null : h.app.note.tableMenu;
  return menu === null ? [] : menu.items.map(([label, on]) => `${label}${on ? "" : " (off)"}`);
}

export function choose(h: Harness, action: string): void {
  if (h.app.focus !== COMMAND_ROW) {
    throw new Error("the command row is open");
  }
  for (const c of action) {
    key(h, c);
  }
  key(h, "enter");
}
