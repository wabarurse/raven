import { caret, selEmpty, selFrom, selTo } from "../../core/editor/core";
import type { Editor } from "../../core/editor/editor";
import type { ModeView, Vim } from "../../core/vim/engine";
import type { App } from "../app";
import type { Command } from "../event";
import { caretToCursor } from "./keys";
import { syncEditor } from "./session";
import { WHEEL_LINES } from "./state";

function typing(engine: Vim): boolean {
  const m = engine.mode().t;
  return m === "insert" || m === "replace";
}

export function press(app: App, count: number): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const s = open.editor.selection();
  const head = s.head;
  const engine = app.vim.engine;
  if (typing(engine)) {
    engine.cursorMoved(open.editor, head);
  } else if (count === 2 && !selEmpty(s)) {
    const from = selFrom(s);
    const to = Math.max(Math.max(0, selTo(s) - 1), from);
    engine.setVisual(open.editor, from, to, { t: "visual" });
  } else if (count === 3) {
    const from = selFrom(s);
    engine.setVisual(open.editor, from, from, { t: "visualLine" });
  } else {
    if (engine.visual() !== null) {
      engine.feed(open.editor, { t: "esc" });
    }
    engine.cursorMoved(open.editor, onChar(open.editor, head));
  }
  app.vim.press = head;
  syncEditor(app);
}

function onChar(editor: Editor, head: number): number {
  return editor.stuckAtWrap() && head > 0 ? head - 1 : head;
}

export function drag(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const s = open.editor.selection();
  const engine = app.vim.engine;
  if (typing(engine)) {
    engine.cursorMoved(open.editor, s.head);
    syncEditor(app);
    return;
  }
  const anchor = app.vim.press ?? s.anchor;
  const head = s.head;
  const visual = engine.visual();
  if (head === anchor && visual === null) {
    return;
  }
  const wrapped = open.editor.stuckAtWrap() && head > 0;
  const cursor = head > anchor || wrapped ? head - 1 : head;
  const m: ModeView = visual === null ? { t: "visual" } : visual[2];
  engine.setVisual(open.editor, anchor, Math.max(cursor, Math.min(anchor, cursor)), m);
  syncEditor(app);
}

export function followView(engine: Vim, editor: Editor, top: number): boolean {
  if (engine.getTop() === top) {
    return false;
  }
  editor.setScrollLine(engine.getTop());
  const [first, last] = editor.cursorLines();
  engine.keepCursorIn(editor, first, last);
  return true;
}

export function wheel(app: App, down: boolean): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const engine = app.vim.engine;
  const [top, height] = open.editor.lineViewport();
  engine.setViewport(top, height);
  const before = engine.cursorOffset(open.editor);
  engine.scrollLines(open.editor, down, WHEEL_LINES);
  if (followView(engine, open.editor, top)) {
    app.vim.scrolled = [open.editor.revision(), engine.cursorOffset(open.editor)];
  }
  const after = engine.cursorOffset(open.editor);
  if (after !== before && engine.mode().t === "insert") {
    engine.cursorMoved(open.editor, after);
  }
  syncEditor(app);
}

export function paste(app: App, text: string): Command[] {
  const engine = app.vim.engine;
  if (engine.mode().t !== "insert") {
    const open = app.note;
    if (open === null) {
      return [];
    }
    const at = engine.cursorOffset(open.editor);
    const rope = open.editor.rope();
    const line = rope.charToLine(at);
    const lineEnd = rope.lineToChar(line) + rope.lineLen(line);
    const after = Math.min(at + 1, lineEnd);
    open.editor.setSelection(caret(at === lineEnd ? at : after));
  } else {
    caretToCursor(app);
  }
  const commands = app.edit({ t: "paste", text });
  const open = app.note;
  if (open !== null) {
    const head = open.editor.selection().head;
    const end = engine.mode().t === "insert" ? head : Math.max(0, head - 1);
    engine.syncCursor(open.editor, end);
  }
  syncEditor(app);
  return commands;
}
