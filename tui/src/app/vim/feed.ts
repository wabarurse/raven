import { caret } from "../../core/editor/core";
import type { Action } from "../../core/editor/types";
import type { Effect } from "../../core/vim/engine";
import { sameKey } from "../../core/vim/engine";
import type { Key } from "../../core/vim/key";
import type { App } from "../app";
import type { Command } from "../event";
import { afterEdit } from "../screens/complete";
import * as toast from "../shell/toast";
import { appKey, runEx, walkJumps } from "./appKeys";
import { beginHost, caretToCursor, endHost } from "./keys";
import { followView } from "./pointer";
import { syncEditor } from "./session";

function isChar(k: Key, ...cs: string[]): boolean {
  return k.t === "char" && cs.includes(k.c);
}

export function feed(app: App, key: Key): Command[] {
  return runEffects(app, feedEffects(app, key));
}

export const feedKey = feed;

export function feedEffects(app: App, key: Key): Effect[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const engine = app.vim.engine;
  const [top, height] = open.editor.lineViewport();
  engine.setViewport(top, height);
  const revision = open.editor.revision();
  const pending = engine.pendingKeys().length > 0;
  const effects = engine.feed(open.editor, key);
  if (open.editor.revision() === revision && app.vim.hasCopies()) {
    app.vim.yanked = true;
  }
  const vertical = isChar(key, "j", "k") || key.t === "down" || key.t === "up";
  if (!pending && vertical && engine.mode().t === "normal" && open.editor.getFolds().length > 0) {
    const at = engine.cursorOffset(open.editor);
    const forward = isChar(key, "j") || key.t === "down";
    const skipped = open.editor.skipFolds(at, forward);
    if (skipped !== at) {
      const rope = open.editor.rope();
      const line = rope.charToLine(Math.min(skipped, rope.lenChars()));
      engine.cursorMoved(open.editor, forward ? rope.lineToChar(line) : skipped);
    }
  }
  if (open.editor.revision() !== revision) {
    open.dirtyAt = app.now;
  }
  if (followView(engine, open.editor, top)) {
    app.vim.scrolled = [open.editor.revision(), engine.cursorOffset(open.editor)];
  }
  syncEditor(app);
  const now = app.note;
  if (now !== null && now.completion !== null) {
    if (engine.mode().t === "insert") {
      afterEdit(app, false);
    } else {
      now.completion = null;
    }
  }
  return effects;
}

export function runEffects(app: App, effects: Effect[]): Command[] {
  const commands: Command[] = [];
  for (const effect of effects) {
    if (effect.t === "message") {
      const error = effect.text.startsWith("E") && /^[0-9]/.test(effect.text.slice(1));
      if (error) {
        toast.error(app, effect.text);
      } else {
        toast.info(app, effect.text);
      }
    } else if (effect.t === "ex") {
      commands.push(...runEx(app, effect.cmd));
    } else if (effect.t === "app") {
      commands.push(...appKey(app, effect.key));
    }
  }
  return commands;
}

function hostEdit(app: App, action: Action, typed: Key[]): Command[] {
  caretToCursor(app);
  const commands = app.edit(action);
  app.vim.engine.hostTyped(typed);
  return commands;
}

function isControl(c: string): boolean {
  const cp = c.codePointAt(0) ?? 0;
  return cp < 0x20 || (cp >= 0x7f && cp < 0xa0);
}

export function insertKey(app: App, key: Key): Command[] {
  if (app.vim.registerNext) {
    app.vim.registerNext = false;
    return feed(app, key);
  }
  if (key.t === "ctrl" && key.c === "r") {
    app.vim.registerNext = true;
    return feed(app, key);
  }
  if (key.t === "char" && !isControl(key.c)) {
    return hostEdit(app, { t: "insert", c: key.c }, [key]);
  }
  if (key.t === "backspace") {
    return hostEdit(app, { t: "backspace" }, [key]);
  }
  if (key.t === "delete") {
    return hostEdit(app, { t: "delete" }, [key]);
  }
  if (key.t === "enter") {
    return hostEdit(app, { t: "newline" }, [key]);
  }
  if (key.t === "tab" || key.t === "shiftTab") {
    return tabKey(app, key);
  }
  if (key.t === "esc") {
    const commands = feed(app, key);
    alignTableLeft(app);
    return commands;
  }
  if ((key.t === "down" || key.t === "up") && rowStep(app, key, false) !== null) {
    return displayMove(app, key.t === "down");
  }
  return feed(app, key);
}

function tabKey(app: App, key: Key): Command[] {
  const forward = key.t === "tab";
  const open = app.note;
  if (open === null) {
    return [];
  }
  const at = app.vim.engine.cursorOffset(open.editor);
  const line = open.editor.rope().charToLine(at);
  if (!open.editor.inTable(line)) {
    return hostEdit(app, { t: forward ? "indent" : "outdent" }, [key]);
  }
  const next = open.editor.tableCellStep(at, forward);
  if (next !== null) {
    open.editor.setSelection(caret(next));
    app.vim.engine.cursorMoved(open.editor, next);
    syncEditor(app);
    return [];
  }
  const end = forward ? open.editor.tableEnd(line) : null;
  if (end !== null) {
    const [stop, columns] = end;
    const row = `\n|${"  |".repeat(columns)}`;
    beginHost(app);
    const now = app.now;
    const current = app.note;
    if (current !== null) {
      current.editor.replaceRange(stop, stop, row, now);
      current.editor.setSelection(caret(stop + 3));
      current.dirtyAt = now;
    }
    endHost(app);
    app.vim.engine.hostTyped([key]);
  }
  return [];
}

function alignTableLeft(app: App): void {
  const open = app.note;
  if (open === null || app.vim.engine.mode().t !== "normal") {
    return;
  }
  const at = app.vim.engine.cursorOffset(open.editor);
  const line = open.editor.rope().charToLine(at);
  const aligned = open.editor.alignedTableAt(line);
  if (aligned === null) {
    return;
  }
  const [from, to, text] = aligned;
  const column = at - open.editor.rope().lineToChar(line);
  open.editor.beginGroup("join");
  const now = app.now;
  open.editor.replaceRange(from, to, text, now);
  open.editor.endGroup();
  open.dirtyAt = now;
  const rope = open.editor.rope();
  const start = rope.lineToChar(Math.min(line, rope.lenLines() - 1));
  app.vim.engine.syncCursor(open.editor, Math.min(start + column, rope.lenChars()));
  syncEditor(app);
}

export function normalKey(app: App, key: Key): Command[] {
  if (isChar(key, "-")) {
    return app.back();
  }
  if (key.t === "enter") {
    return enterHere(app) ?? feed(app, key);
  }
  if (isChar(key, "u") || (key.t === "ctrl" && key.c === "z")) {
    const commands = feed(app, key);
    commands.push(...app.afterUndo());
    return commands;
  }
  if (isChar(key, " ")) {
    return spaceHere(app) ?? feed(app, key);
  }
  if (isChar(key, "?")) {
    return app.runCommand("help.open");
  }
  if ((isChar(key, "j", "k") || key.t === "down" || key.t === "up") && rowStep(app, key, false) !== null) {
    return displayMove(app, isChar(key, "j") || key.t === "down");
  }
  if ((key.t === "ctrl" && key.c === "o") || key.t === "tab") {
    const before = app.note === null ? null : app.vim.engine.cursorOffset(app.note.editor);
    const effects = feedEffects(app, key);
    const failed = effects.some((e) => e.t === "bell");
    const commands = runEffects(app, effects);
    const after = app.note === null ? null : app.vim.engine.cursorOffset(app.note.editor);
    if (failed && before === after) {
      commands.push(...walkJumps(app, key.t === "ctrl"));
    }
    return commands;
  }
  return feed(app, key);
}

export function pendingKey(app: App, key: Key): Command[] {
  const p = app.vim.engine.pendingKeys();
  const g = p.length === 1 && p[0] !== undefined && sameKey(p[0], { t: "char", c: "g" });
  const down = g ? rowStep(app, key, true) : null;
  if (down !== null) {
    app.vim.engine.clearPending();
    return displayMove(app, down);
  }
  return feed(app, key);
}

export function visualKey(app: App, key: Key): Command[] {
  const p = app.vim.engine.pendingKeys();
  const g = p.length === 1 && p[0] !== undefined && sameKey(p[0], { t: "char", c: "g" });
  if (p.length === 0 || g) {
    const down = rowStep(app, key, g);
    if (down !== null) {
      app.vim.engine.clearPending();
      return displayMove(app, down);
    }
  }
  return feed(app, key);
}

function rowStep(app: App, key: Key, afterG: boolean): boolean | null {
  if (app.vim.engine.getRecording() !== null) {
    return null;
  }
  if (isChar(key, "j")) {
    return true;
  }
  if (isChar(key, "k")) {
    return false;
  }
  if (key.t === "down" && !afterG) {
    return true;
  }
  if (key.t === "up" && !afterG) {
    return false;
  }
  return null;
}

function displayMove(app: App, down: boolean): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const engine = app.vim.engine;
  const at = engine.cursorOffset(open.editor);
  const dg = app.vim.displayGoal;
  const goalIn = dg !== null && dg[0] === at ? dg[1] : null;
  const stepped = open.editor.displayStep(at, down, goalIn);
  if (stepped === null) {
    app.nothingChanged();
    return [];
  }
  const [target, goal] = stepped;
  const rope = open.editor.rope();
  const fromLine = rope.charToLine(at);
  const toLine = rope.charToLine(target);
  engine.cursorMoved(open.editor, target);
  syncEditor(app);
  const current = app.note;
  if (fromLine !== toLine && current !== null) {
    const landed = current.editor.lineEdgeOffset(toLine, !down, goal);
    if (landed !== engine.cursorOffset(current.editor)) {
      engine.cursorMoved(current.editor, landed);
      syncEditor(app);
    }
  }
  if (app.note !== null) {
    app.vim.displayGoal = [engine.cursorOffset(app.note.editor), goal];
  }
  return [];
}

function currentLine(app: App): string | null {
  const open = app.note;
  if (open === null) {
    return null;
  }
  const at = app.vim.engine.cursorOffset(open.editor);
  const rope = open.editor.rope();
  return rope.line(rope.charToLine(at));
}

function spaceHere(app: App): Command[] | null {
  const text = currentLine(app);
  return text === null ? null : app.quickLookLine(text);
}

function enterHere(app: App): Command[] | null {
  const text = currentLine(app);
  if (text === null) {
    return null;
  }
  const entered = app.enterAttachment(text);
  if (entered !== null) {
    return entered;
  }
  const open = app.note;
  if (open === null) {
    return null;
  }
  const link = open.editor.linkAt(app.vim.engine.cursorOffset(open.editor));
  if (link === null) {
    return null;
  }
  if (link.kind === "embed") {
    return app.runCommand("attachment.open");
  }
  return app.follow(open.editor.follow(link));
}
