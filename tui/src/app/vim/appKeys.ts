import type { ExCommand } from "../../core/vim/ex";
import type { AppKey } from "../../core/vim/parse";
import type { App } from "../app";
import { findEx } from "../commands/ex";
import type { Command } from "../event";
import { fold, type NoteFold } from "../screens/note";
import { openPopup } from "../shell/update";
import * as toast from "../shell/toast";
import { caretToCursor, leaveVisualAfterHost } from "./keys";
import { syncEditor, visualSelection } from "./session";

export function appKey(app: App, key: AppKey): Command[] {
  switch (key.t) {
    case "refine": {
      const s = visualSelection(app);
      if (s !== null && app.note !== null) {
        app.note.editor.setSelection(s);
      } else {
        caretToCursor(app);
      }
      const commands = app.runCommand("note.refine");
      leaveVisualAfterHost(app);
      return commands;
    }
    case "peek":
      return peek(app);
    case "back":
      return app.back();
    case "followLink": {
      caretToCursor(app);
      const f = app.note === null ? null : app.note.editor.followAtCaret();
      if (f === null) {
        toast.error(app, "no link under the cursor");
        return [];
      }
      return app.follow(f);
    }
    case "backlinks":
      return app.note === null ? [] : app.showBacklinks(app.note.id);
    case "openUrl":
      return openUrl(app);
    case "toggleTask":
      caretToCursor(app);
      return app.edit({ t: "toggleTask" });
    case "alternateNote": {
      const id = app.vim.alternate;
      if (id !== null && app.notes.some((n) => n.id === id)) {
        return openAt(app, id, null, false);
      }
      toast.error(app, "no alternate note");
      return [];
    }
    case "writeQuit": {
      const commands = app.flushDraft();
      commands.push(...app.back());
      return commands;
    }
    case "quitDiscard":
      return quitDiscard(app);
    case "fold":
      return foldKey(app, key.c);
    case "help":
      return app.runCommand("help.open");
    case "share":
      return app.runCommand("note.share");
  }
}

function foldKey(app: App, c: string): Command[] {
  caretToCursor(app);
  const which: NoteFold | null = c === "o" ? "open" : c === "c" ? "here" : c === "R" ? "openAll" : c === "M" ? "all" : null;
  if (which === null) {
    const open = app.note;
    if (open !== null) {
      open.editor.toggleFold(open.editor.rope().charToLine(open.editor.selection().head));
    }
    return [];
  }
  return fold(app, which);
}

function isBlank(c: string): boolean {
  return /^\s$/u.test(c) || "<>()\"'".includes(c);
}

function openUrl(app: App): Command[] {
  caretToCursor(app);
  const open = app.note;
  if (open === null) {
    return [];
  }
  const f = open.editor.followAtCaret();
  if (f !== null && f.t === "external") {
    return [{ t: "openUrl", url: f.url }];
  }
  const at = open.editor.selection().head;
  const rope = open.editor.rope();
  const line = rope.charToLine(at);
  const text = [...rope.line(line)];
  const col = at - rope.lineToChar(line);
  let from = Math.min(col, text.length);
  while (from > 0 && !isBlank(text[from - 1] ?? " ")) {
    from -= 1;
  }
  let to = Math.min(col, text.length);
  while (to < text.length && !isBlank(text[to] ?? " ")) {
    to += 1;
  }
  const word = text.slice(from, to).join("").replace(/[.,;:]+$/, "");
  if (word.startsWith("http://") || word.startsWith("https://")) {
    return [{ t: "openUrl", url: word }];
  }
  toast.error(app, "no web address under the cursor");
  return [];
}

function peek(app: App): Command[] {
  caretToCursor(app);
  const open = app.note;
  if (open === null) {
    return [];
  }
  const f = open.editor.followAtCaret();
  if (f !== null && f.t === "create") {
    toast.info(app, `no note is called “${f.title}” yet: gd makes it`);
    return [];
  }
  if (f !== null && f.t === "external") {
    toast.info(app, f.url);
    return [];
  }
  const note = f !== null && f.t === "note" ? app.notes.find((n) => n.id === f.id) : undefined;
  if (note === undefined) {
    toast.error(app, "no link under the cursor");
    return [];
  }
  openPopup(app, { t: "peek", title: note.title, lines: rustLines(note.content), scroll: 0 });
  return [];
}

export function rustLines(text: string): string[] {
  if (text === "") {
    return [];
  }
  const parts = text.split("\n");
  if (parts[parts.length - 1] === "") {
    parts.pop();
  }
  return parts.map((l) => (l.endsWith("\r") ? l.slice(0, -1) : l));
}

function quitDiscard(app: App): Command[] {
  const open = app.note;
  if (open === null) {
    return app.back();
  }
  const steps = Math.max(0, open.editor.historyDepth()[0] - open.openedDepth);
  if (steps > 1) {
    app.shell.confirm = { t: "discard", steps };
    return [];
  }
  return discard(app);
}

export function discard(app: App): Command[] {
  const open = app.note;
  if (open !== null) {
    const steps = Math.max(0, open.editor.historyDepth()[0] - open.openedDepth);
    let changed = false;
    for (let i = 0; i < steps; i++) {
      changed = open.editor.undo() !== null || changed;
    }
    if (changed) {
      open.dirtyAt = app.now;
    }
  }
  const commands = app.flushDraft();
  commands.push(...app.back());
  return commands;
}

export function runEx(app: App, command: ExCommand): Command[] {
  if (command.name === "") {
    return [];
  }
  const spec = findEx(command.name);
  if (spec === null) {
    toast.error(app, `not a command: ${command.name}`);
    return [];
  }
  return spec.run(app, command.args.trim(), command.bang);
}

export function walkJumps(app: App, backwards: boolean): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const here: [string, number] = [open.id, app.vim.engine.cursorOffset(open.editor)];
  const vim = app.vim;
  if (backwards) {
    if (vim.jumpAt === 0) {
      return [];
    }
    if (vim.jumpAt === vim.jumps.length) {
      vim.jumps = vim.jumps.filter(([id]) => id !== here[0]);
      vim.jumps.push(here);
      vim.jumpAt = vim.jumps.length - 1;
    }
    if (vim.jumpAt === 0) {
      return [];
    }
    vim.jumpAt -= 1;
  } else {
    if (vim.jumpAt + 1 >= vim.jumps.length) {
      return [];
    }
    vim.jumpAt += 1;
  }
  const target = vim.jumps[vim.jumpAt];
  if (target === undefined) {
    return [];
  }
  return openAt(app, target[0], target[1], true);
}

export function openAt(app: App, id: string, offset: number | null, walking: boolean): Command[] {
  app.vim.walking = walking;
  const commands = app.openNote(id);
  app.vim.walking = false;
  const open = app.note;
  if (offset !== null && open !== null && open.id === id) {
    const at = Math.min(offset, open.editor.lenChars());
    open.editor.jump(at);
    app.vim.engine.syncCursor(open.editor, at);
    syncEditor(app);
  }
  return commands;
}
