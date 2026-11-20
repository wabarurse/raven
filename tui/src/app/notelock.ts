import { FileLock, heldElsewhere as lockHeldElsewhere, noteLockPath, tryLock } from "../store/locks";
import type { App } from "./app";
import { putBack } from "./apply";
import { store, type Command } from "./event";
import * as toast from "./shell/toast";
import { syncEditor } from "./vim/session";

export const READ_ONLY = "note open in another raven-tui (read-only)";
export const EDITABLE = "the other raven-tui closed this note: you can edit it now";
export const REFUSED = "this note is open in another raven-tui (read-only here)";
export const RETRY_MS = 1000;

let locksDir: string | null = null;

export function init(dir: string): void {
  if (locksDir === null) {
    locksDir = dir;
  }
}

export class NoteLockState {
  held: [string, FileLock] | null = null;
  readOnly: string | null = null;
  retryAt = 0;
}

export function readOnly(app: App): boolean {
  return app.note !== null && app.noteLock.readOnly === app.note.id;
}

export function heldElsewhere(app: App, id: string): boolean {
  if (locksDir === null) {
    return false;
  }
  const held = app.noteLock.held;
  if (held !== null && held[0] === id) {
    return false;
  }
  if (app.noteLock.readOnly === id) {
    return true;
  }
  return lockHeldElsewhere(noteLockPath(locksDir, id));
}

export function deadline(app: App): number | null {
  return readOnly(app) ? app.noteLock.retryAt : null;
}

export function afterUpdate(app: App, commands: Command[]): void {
  const dir = locksDir;
  if (dir === null) {
    return;
  }
  const openId = app.note === null ? null : app.note.id;
  const lock = app.noteLock;
  if (lock.held !== null && lock.held[0] !== openId) {
    lock.held[1].release();
    lock.held = null;
  }
  if (lock.readOnly !== null && lock.readOnly !== openId) {
    lock.readOnly = null;
  }
  if (openId === null) {
    return;
  }
  const holding = lock.held !== null && lock.held[0] === openId;
  const waiting = lock.readOnly === openId;
  if (!holding && (!waiting || app.now >= lock.retryAt)) {
    const got = tryLock(noteLockPath(dir, openId));
    if (got.ok && got.data !== null) {
      lock.held = [openId, got.data];
      commands.push(store({ t: "load" }));
      if (waiting) {
        lock.readOnly = null;
        toast.success(app, EDITABLE);
        app.requestDraw();
      }
    } else if (got.ok) {
      if (!waiting) {
        lock.readOnly = openId;
        app.requestDraw();
      }
      lock.retryAt = app.now + RETRY_MS;
    }
  }
  if (readOnly(app)) {
    keepAsStored(app);
  }
  dropRefused(app, commands);
}

function keepAsStored(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const stored = app.notes.find((n) => n.id === open.id);
  if (stored === undefined) {
    return;
  }
  const changed = (): boolean => open.editor.text() !== stored.content || open.dirtyAt !== null || open.inFlight !== null;
  const m = app.vim.engine.mode().t;
  const typing = m === "insert" || m === "replace";
  if (!changed() && !typing) {
    return;
  }
  if (typing) {
    app.vim.engine.feed(open.editor, { t: "esc" });
  }
  if (changed()) {
    putBack(open, stored.content);
    app.vim.engine.syncCursor(open.editor, Math.min(open.editor.selection().head, open.editor.lenChars()));
  }
  syncEditor(app);
  toast.error(app, REFUSED);
}

function guardedId(command: Command): string | null {
  if (command.t !== "store") {
    return null;
  }
  const r = command.request;
  if (r.t === "save" || r.t === "rename" || r.t === "trash" || r.t === "setPublic" || r.t === "deleteForever" || r.t === "saveUndo") {
    return r.id;
  }
  return null;
}

function dropRefused(app: App, commands: Command[]): void {
  let refused = false;
  const checked = new Map<string, boolean>();
  const kept = commands.filter((command) => {
    const id = guardedId(command);
    if (id === null) {
      return true;
    }
    let held = checked.get(id);
    if (held === undefined) {
      held = heldElsewhere(app, id);
      checked.set(id, held);
    }
    if (held && !(command.t === "store" && command.request.t === "saveUndo")) {
      refused = true;
    }
    return !held;
  });
  commands.splice(0, commands.length, ...kept);
  if (refused) {
    toast.error(app, REFUSED);
  }
}
