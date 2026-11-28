import { caret, selEmpty, selEq, selFrom, selTo } from "../../core/editor/core";
import type { Selection } from "../../core/editor/history";
import type { Rope } from "../../core/rope";
import type { ModeView } from "../../core/vim/engine";
import { emptyNoteState } from "../../core/vim/engine";
import type { Pos } from "../../core/vim/doc";
import { keyNotation } from "../../core/vim/key";
import type { App } from "../app";
import type { Command } from "../event";
import type { KeyMode } from "../keymap/types";
import { NOTE } from "../screens/ids";
import { isTop } from "../shell/pages";
import * as toast from "../shell/toast";

export const COPIED = "copied";
export const SELECT_FIRST = "select text first: drag over it (or v / V), then cmd-c";

export type CursorShape = "block" | "bar" | "underline";

export function cursorSequence(shape: CursorShape): string {
  return shape === "block" ? "\x1b[2 q" : shape === "bar" ? "\x1b[6 q" : "\x1b[4 q";
}

export function active(app: App): boolean {
  return app.focus === NOTE && app.note !== null && isTop(app, "editor");
}

export function mode(app: App): ModeView {
  return active(app) ? app.vim.engine.mode() : { t: "normal" };
}

export function keyMode(m: ModeView): KeyMode {
  if (m.t === "insert" || m.t === "replace") {
    return "insert";
  }
  if (m.t === "visual" || m.t === "visualLine" || m.t === "visualBlock") {
    return "visual";
  }
  return "normal";
}

export function label(m: ModeView): string {
  switch (m.t) {
    case "normal":
    case "operatorPending":
      return "NORMAL";
    case "insert":
      return "INSERT";
    case "replace":
      return "REPLACE";
    case "visual":
      return "VISUAL";
    case "visualLine":
      return "V-LINE";
    case "visualBlock":
      return "V-BLOCK";
    case "cmdLine":
      return m.kind === ":" ? "COMMAND" : "SEARCH";
  }
}

export function cursorShape(app: App): CursorShape {
  const m = mode(app);
  if (m.t === "insert" || m.t === "cmdLine") {
    return "bar";
  }
  if (m.t === "replace" || m.t === "operatorPending") {
    return "underline";
  }
  return "block";
}

export function cmdline(app: App): [string, string] | null {
  return active(app) ? app.vim.engine.getCmdline() : null;
}

export function showcmd(app: App): string {
  const engine = app.vim.engine;
  let out = engine.pendingKeys().map(keyNotation).join("");
  const register = engine.getRecording();
  if (register !== null) {
    if (out !== "") {
      out += "  ";
    }
    out += `recording @${register}`;
  }
  return out;
}

export function adopt(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  open.editor.setExplicitUndo(true);
  open.editor.setCellEditing(false);
  if (open.editor.mode() === "reading") {
    open.editor.setMode("live");
  }
  open.openedDepth = open.editor.historyDepth()[0];
  const state = app.vim.notes.get(open.id) ?? emptyNoteState();
  app.vim.notes.delete(open.id);
  app.vim.engine.setNoteState(open.editor, state, open.editor.selection().head);
  app.vim.last = null;
  app.vim.press = null;
  app.vim.registerNext = false;
  syncEditor(app);
}

export function park(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const state = app.vim.engine.takeNoteState(open.editor);
  open.editor.setCursorAt(null);
  app.vim.notes.set(open.id, state);
  app.vim.last = null;
}

export function leavingFor(app: App, next: string): void {
  const open = app.note;
  if (open === null || open.id === next) {
    return;
  }
  app.vim.alternate = open.id;
  if (app.vim.walking) {
    return;
  }
  const here: [string, number] = [open.id, app.vim.engine.cursorOffset(open.editor)];
  const vim = app.vim;
  vim.jumps = vim.jumps.slice(0, vim.jumpAt).filter(([id]) => id !== here[0]);
  vim.jumps.push(here);
  if (vim.jumps.length > 100) {
    vim.jumps.shift();
  }
  vim.jumpAt = vim.jumps.length;
}

export function forget(app: App, id: string): void {
  app.vim.notes.delete(id);
  app.vim.jumps = app.vim.jumps.filter(([other]) => other !== id);
  app.vim.jumpAt = Math.min(app.vim.jumpAt, app.vim.jumps.length);
}

function lineStart(rope: Rope, line: number): number {
  return rope.lineToChar(Math.min(line, rope.lenLines() - 1));
}

function lineEnd(rope: Rope, line: number): number {
  const l = Math.min(line, rope.lenLines() - 1);
  return rope.lineToChar(l) + rope.lineLen(l);
}

function offsetOf(rope: Rope, p: Pos): number {
  return Math.min(lineStart(rope, p.line) + p.col, lineEnd(rope, p.line));
}

export function syncEditor(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const engine = app.vim.engine;
  const editor = open.editor;
  const cursor = engine.cursorOffset(editor);
  const scrolled = app.vim.scrolled;
  const held = scrolled !== null && scrolled[0] === editor.revision() && scrolled[1] === cursor;
  if (!held) {
    app.vim.scrolled = null;
  }
  editor.holdScrolloff(held);
  let selection: Selection;
  let drawn: number | null = null;
  const visual = engine.visual();
  if (visual !== null) {
    const [anchor, at, m] = visual;
    const rope = editor.rope();
    const a = offsetOf(rope, anchor);
    const c = offsetOf(rope, at);
    if (m.t === "visualLine") {
      const lo = Math.min(anchor.line, at.line);
      const hi = Math.max(anchor.line, at.line);
      selection = at.line >= anchor.line ? { anchor: lineStart(rope, lo), head: lineEnd(rope, hi) } : { anchor: lineEnd(rope, hi), head: lineStart(rope, lo) };
    } else if (c >= a) {
      selection = { anchor: a, head: c };
    } else {
      selection = { anchor: Math.min(a + 1, lineEnd(rope, anchor.line)), head: c };
    }
    drawn = cursor;
  } else if (engine.mode().t === "insert" && !selEmpty(editor.selection()) && editor.selection().head === cursor) {
    selection = editor.selection();
  } else {
    selection = caret(cursor);
  }
  const current = engine.mode().t;
  if (current !== "insert" && current !== "replace") {
    editor.dropWrapStick();
  }
  editor.setCursorAt(drawn);
  if (!selEq(editor.selection(), selection)) {
    editor.setSelection(selection);
  }
  editor.keepCursorVisible();
  editor.holdScrolloff(false);
  app.vim.last = [open.id, open.editor.revision(), open.editor.selection()];
}

export function visualSelection(app: App): Selection | null {
  const open = app.note;
  const visual = app.vim.engine.visual();
  if (open === null || visual === null) {
    return null;
  }
  const [anchor, at, m] = visual;
  const rope = open.editor.rope();
  if (m.t === "visualLine") {
    return { anchor: rope.lineToChar(Math.min(anchor.line, at.line)), head: lineEnd(rope, Math.max(anchor.line, at.line)) };
  }
  const a = offsetOf(rope, anchor);
  const c = offsetOf(rope, at);
  const lo = Math.min(a, c);
  const hi = Math.max(a, c);
  return { anchor: lo, head: Math.min(hi + 1, lineEnd(rope, rope.charToLine(hi))) };
}

export function visualText(app: App): string | null {
  const open = app.note;
  const s = visualSelection(app);
  if (open === null || s === null) {
    return null;
  }
  return open.editor.rope().slice(selFrom(s), selTo(s));
}

export function afterUpdate(app: App, commands: Command[]): void {
  const copies = app.vim.takeCopies();
  if (app.vim.yanked && copies.length > 0) {
    toast.success(app, COPIED);
  }
  app.vim.yanked = false;
  commands.push(...copies.map((text): Command => ({ t: "copy", text })));
  const open = app.note;
  if (open === null) {
    return;
  }
  const seen: [string, number, Selection] = [open.id, open.editor.revision(), open.editor.selection()];
  const last = app.vim.last;
  if (last === null || last[0] !== seen[0] || last[1] !== seen[1] || !selEq(last[2], seen[2])) {
    const head = open.editor.selection().head;
    if (last !== null && last[0] === seen[0] && last[1] !== seen[1]) {
      app.vim.engine.syncCursor(open.editor, head);
    } else {
      app.vim.engine.cursorMoved(open.editor, head);
    }
    if (app.vim.engine.visual() !== null) {
      app.vim.engine.feed(open.editor, { t: "esc" });
    }
    syncEditor(app);
  }
}

export function insertIfEmpty(app: App): void {
  const open = app.note;
  if (open === null || open.editor.text() !== "") {
    return;
  }
  app.vim.engine.startInsert(open.editor, 0);
  syncEditor(app);
}

export function setLineNumbers(app: App, value: string): void {
  app.vim.numbers = value === "absolute" || value === "relative";
  app.vim.relative = value === "relative";
}
