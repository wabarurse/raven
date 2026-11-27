import { caret, selEmpty, selEq, selFrom } from "../../core/editor/core";
import type { ModeView } from "../../core/vim/engine";
import { normalize, type Key } from "../../core/vim/key";
import type { App } from "../app";
import type { Command } from "../event";
import { resolveIn } from "../keymap";
import type { Context, Target } from "../keymap/types";
import type { KeyEvent } from "../keys";
import { isOpen as completionOpen } from "../screens/complete";
import { keyContext as refineContext } from "../refine/flow";
import * as toast from "../shell/toast";
import { feed, insertKey, normalKey, pendingKey, visualKey } from "./feed";
import { active, COPIED, keyMode, SELECT_FIRST, syncEditor, visualSelection } from "./session";
import { completeLine } from "../commands/ex";

export function toVimKey(key: KeyEvent): Key | null {
  const ctrl = key.mods.ctrl || key.mods.super;
  const c = key.code;
  switch (c.t) {
    case "char":
      return ctrl ? normalize({ t: "ctrl", c: asciiLower(c.c) }) : { t: "char", c: c.c };
    case "esc":
      return { t: "esc" };
    case "enter":
      return { t: "enter" };
    case "backspace":
      return ctrl ? { t: "ctrl", c: "w" } : { t: "backspace" };
    case "delete":
      return { t: "delete" };
    case "tab":
      return key.mods.shift ? { t: "shiftTab" } : { t: "tab" };
    case "backTab":
      return { t: "shiftTab" };
    case "up":
    case "down":
    case "left":
    case "right":
    case "home":
    case "end":
    case "pageUp":
    case "pageDown":
      return { t: c.t };
    default:
      return null;
  }
}

function asciiLower(c: string): string {
  return /^[A-Z]$/.test(c) ? c.toLowerCase() : c;
}

export function textFieldKey(key: KeyEvent, typing: boolean): Key | null {
  const { alt, ctrl, super: cmd } = key.mods;
  const word = (left: boolean): Key => (typing ? { t: left ? "wordLeft" : "wordRight" } : { t: "char", c: left ? "b" : "w" });
  const c = key.code;
  if (c.t === "backspace" && cmd && typing) {
    return { t: "ctrl", c: "u" };
  }
  if (c.t === "backspace" && alt && typing) {
    return { t: "ctrl", c: "w" };
  }
  if (c.t === "left" && (alt || ctrl)) {
    return word(true);
  }
  if (c.t === "right" && (alt || ctrl)) {
    return word(false);
  }
  if (c.t === "char" && c.c === "b" && alt && !ctrl && !cmd) {
    return word(true);
  }
  if (c.t === "char" && c.c === "f" && alt && !ctrl && !cmd) {
    return word(false);
  }
  return null;
}

function cmdCopy(app: App, cut: boolean): Command[] {
  const open = app.note;
  if (open !== null && app.vim.engine.mode().t === "insert" && !selEmpty(open.editor.selection())) {
    const commands = app.edit({ t: cut ? "cut" : "copy" });
    toast.success(app, COPIED);
    return commands;
  }
  if (app.vim.engine.visual() === null) {
    toast.info(app, SELECT_FIRST);
    return [];
  }
  return feed(app, { t: "char", c: cut ? "d" : "y" });
}

function isInsertLike(m: ModeView): boolean {
  return m.t === "insert" || m.t === "replace";
}

export function onKey(app: App, key: KeyEvent): Command[] | null {
  if (!active(app)) {
    return null;
  }
  const m = app.vim.engine.mode();
  const c = key.code;
  if (key.mods.super && !key.mods.ctrl && c.t === "char" && (c.c === "c" || c.c === "x") && m.t !== "cmdLine") {
    return cmdCopy(app, c.c === "x");
  }
  if (m.t === "cmdLine") {
    if (m.kind === ":" && c.t === "tab") {
      completeCmdline(app);
      return [];
    }
    const k = textFieldKey(key, true) ?? toVimKey(key);
    return k === null ? [] : feed(app, k);
  }
  const pending = app.vim.engine.pendingKeys().length > 0;
  const contexts: Context[] = [];
  const insert = isInsertLike(m);
  if (insert && completionOpen(app)) {
    contexts.push("completion");
  }
  if (m.t === "normal" && !pending) {
    contexts.push(...refineContext(app));
  }
  contexts.push("editor", "global");
  if (!pending) {
    const r = resolveIn(contexts, keyMode(m), null, key);
    if (r.t === "row") {
      return runRow(app, r.row.target, r.row.context);
    }
  }
  if (!pending && (key.mods.ctrl || key.mods.super) && (c.t === "home" || c.t === "end")) {
    let keys: Key[];
    if (c.t === "home" && !insert) {
      keys = [{ t: "char", c: "g" }, { t: "char", c: "g" }];
    } else if (c.t === "end" && !insert) {
      keys = [{ t: "char", c: "G" }, { t: "char", c: "$" }];
    } else if (c.t === "home") {
      keys = [{ t: "ctrl", c: "o" }, { t: "char", c: "g" }, { t: "char", c: "g" }];
    } else {
      keys = [{ t: "ctrl", c: "o" }, { t: "char", c: "G" }, { t: "end" }];
    }
    return keys.flatMap((k) => feed(app, k));
  }
  return onPlainKey(app, key, m, pending, insert);
}

function onPlainKey(app: App, key: KeyEvent, m: ModeView, pending: boolean, typing: boolean): Command[] {
  const c = key.code;
  const field = textFieldKey(key, typing);
  if (field !== null) {
    if (typing && c.t === "backspace" && key.mods.super) {
      const commands: Command[] = [];
      for (let i = 0; i < 3; i++) {
        const open = app.note;
        if (open === null) {
          break;
        }
        const at = app.vim.engine.cursorOffset(open.editor);
        const rope = open.editor.rope();
        if (at === rope.lineToChar(rope.charToLine(at))) {
          break;
        }
        commands.push(...insertKey(app, { t: "ctrl", c: "u" }));
      }
      return commands;
    }
    if (m.t === "insert") {
      return insertKey(app, field);
    }
    if (m.t === "normal" && !pending) {
      return normalKey(app, field);
    }
    return feed(app, field);
  }
  if (key.mods.alt && c.t === "char") {
    const commands = feed(app, { t: "esc" });
    const plain: KeyEvent = { ...key, mods: { ...key.mods, alt: false } };
    commands.push(...(onKey(app, plain) ?? []));
    return commands;
  }
  const k = toVimKey(key);
  if (k === null) {
    app.nothingChanged();
    return [];
  }
  if (m.t === "insert") {
    return insertKey(app, k);
  }
  if (m.t === "normal" && !pending) {
    return normalKey(app, k);
  }
  if ((m.t === "normal" || m.t === "operatorPending") && pending) {
    return pendingKey(app, k);
  }
  if (m.t === "visual" || m.t === "visualLine" || m.t === "visualBlock") {
    return visualKey(app, k);
  }
  return feed(app, k);
}

function runRow(app: App, target: Target, context: Context): Command[] {
  if (target.t === "command") {
    const completion = context === "completion";
    if (completion) {
      beginHost(app);
    }
    const commands = app.runCommand(target.id);
    if (completion) {
      endHost(app);
    }
    return commands;
  }
  const selection = visualSelection(app);
  if (selection !== null) {
    if (app.note !== null) {
      app.note.editor.setSelection(selection);
    }
    const commands = app.edit(target.action);
    leaveVisualAfterHost(app);
    return commands;
  }
  caretToCursor(app);
  return app.edit(target.action);
}

export function beginHost(app: App): void {
  const group = app.vim.engine.hostGroup();
  if (app.note !== null) {
    app.note.editor.beginGroup(group);
  }
}

export function endHost(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  open.editor.endGroup();
  app.vim.engine.syncCursor(open.editor, open.editor.selection().head);
  syncEditor(app);
}

export function caretToCursor(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const at = app.vim.engine.cursorOffset(open.editor);
  const s = open.editor.selection();
  const placeholder = app.vim.engine.mode().t === "insert" && !selEmpty(s) && s.head === at;
  if (!selEq(s, caret(at)) && !placeholder) {
    open.editor.setSelection(caret(at));
  }
}

export function leaveVisualAfterHost(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  if (app.vim.engine.visual() !== null) {
    const head = selFrom(open.editor.selection());
    app.vim.engine.feed(open.editor, { t: "esc" });
    app.vim.engine.cursorMoved(open.editor, head);
  }
  syncEditor(app);
}

function completeCmdline(app: App): void {
  const line = app.vim.engine.getCmdline();
  if (line === null) {
    return;
  }
  const done = completeLine(app, line[1]);
  if (done !== null) {
    app.vim.engine.setCmdlineText(done);
  }
}
