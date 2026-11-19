import { STATE_KEYS } from "../../store/state";
import type { App } from "../app";
import { store, type Command } from "../event";
import { ATTACH_VIEWER, GRAPH, HNOTE, LIST, NOTE, type ScreenId } from "../screens/ids";
import { Open } from "../screens/open";
import { hold } from "../screens/list";
import * as session from "../vim/session";
import { noPending, samePage, type Page, type Position, type ShellState } from "./state";

const LIST_PAGE: Page = { t: "list" };
const EDITOR_PAGE: Page = { t: "editor" };

export function pageScreen(p: Page): ScreenId {
  switch (p.t) {
    case "list":
      return LIST;
    case "editor":
      return NOTE;
    case "graph":
      return GRAPH;
    case "hnote":
      return HNOTE;
    case "viewer":
      return ATTACH_VIEWER;
  }
}

export function restore(app: App, saved: unknown): void {
  if (typeof saved !== "object" || saved === null || Array.isArray(saved)) {
    return;
  }
  const out = new Map<string, Position>();
  const num = (v: unknown, key: string): number | null => {
    if (typeof v !== "object" || v === null) {
      return null;
    }
    const n: unknown = Reflect.get(v, key);
    return typeof n === "number" && Number.isInteger(n) && n >= 0 ? n : null;
  };
  for (const [id, value] of Object.entries(saved)) {
    const anchor = num(value, "anchor");
    const head = num(value, "head");
    if (anchor !== null && head !== null) {
      out.set(id, { anchor, head, scrollTop: num(value, "scrollTop") ?? 0 });
    }
  }
  app.shell.positions = out;
}

function positionsSetting(positions: ReadonlyMap<string, Position>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const id of [...positions.keys()].sort()) {
    const at = positions.get(id);
    if (at !== undefined) {
      out[id] = { anchor: at.anchor, head: at.head, scrollTop: at.scrollTop };
    }
  }
  return out;
}

export function top(app: App): Page {
  return app.shell.stack[app.shell.stack.length - 1] ?? LIST_PAGE;
}

export function isTop(app: App, t: Page["t"]): boolean {
  return top(app).t === t;
}

export function viewerOpen(app: App): boolean {
  return isTop(app, "viewer");
}

export function has(app: App, page: Page): boolean {
  return app.shell.stack.some((p) => samePage(p, page));
}

function focusTop(app: App): void {
  app.focus = pageScreen(top(app));
}

export function push(app: App, page: Page): void {
  if (isTop(app, "list") && page.t !== "list") {
    hold(app, true);
  }
  if (!samePage(top(app), page)) {
    app.shell.stack.push(page);
  }
  app.shell.pending = noPending();
  focusTop(app);
}

export function pop(app: App): Command[] {
  if (app.shell.stack.length <= 1) {
    return [];
  }
  const page = app.shell.stack.pop() ?? LIST_PAGE;
  let commands: Command[] = [];
  if (page.t === "editor") {
    commands = closeNote(app);
  } else if (page.t === "hnote") {
    app.hnotes.pane = null;
  } else if (page.t === "viewer") {
    app.attach.viewer = null;
    app.attach.dialog = null;
  }
  app.shell.pending = noPending();
  return commands;
}

export function back(app: App): Command[] {
  const commands = pop(app);
  focusTop(app);
  return commands;
}

export function replaceTop(app: App): Command[] {
  const t = top(app).t;
  return t === "list" || t === "editor" ? [] : pop(app);
}

function makeOpen(app: App, id: string): Open | null {
  const note = app.notes.find((n) => n.id === id);
  if (note === undefined) {
    return null;
  }
  const open = new Open(note);
  open.editor.setMode(app.modes.get(id) ?? "live");
  open.editor.setExplicitUndo(true);
  const history = app.shell.histories.get(id);
  if (history !== undefined) {
    app.shell.histories.delete(id);
    open.editor.adoptHistory(history);
  }
  return open;
}

export function park(shell: ShellState, open: Open): void {
  if (open.editor.hasHistory()) {
    shell.histories.set(open.id, open.editor.takeHistory());
  } else if (shell.histories.size > 0) {
    shell.histories.delete(open.id);
  }
}

function remember(shell: ShellState, open: Open): void {
  const s = open.editor.selection();
  const position: Position = { anchor: s.anchor, head: s.head, scrollTop: open.editor.scrollLine() };
  const old = shell.positions.get(open.id);
  if (old === undefined || old.anchor !== position.anchor || old.head !== position.head || old.scrollTop !== position.scrollTop) {
    shell.positions.set(open.id, position);
    shell.positionsDirty = true;
  }
}

export function rememberPosition(app: App): void {
  if (app.note !== null) {
    remember(app.shell, app.note);
  }
}

export function restorePosition(app: App): void {
  const open = app.note;
  if (open === null) {
    return;
  }
  const at = app.shell.positions.get(open.id);
  if (at !== undefined) {
    open.editor.setSelection({ anchor: at.anchor, head: at.head });
    open.editor.setScrollLine(at.scrollTop);
  }
}

function closeNote(app: App): Command[] {
  session.park(app);
  const commands = app.flushDraft();
  rememberPosition(app);
  const open = app.note;
  app.note = null;
  if (open !== null) {
    park(app.shell, open);
    if (open.inFlight !== null) {
      app.shell.leaving.push(open);
    }
  }
  return commands;
}

function showEditor(app: App): void {
  const t = top(app).t;
  if (t === "hnote" || t === "viewer") {
    pop(app);
    if (!isTop(app, "editor")) {
      push(app, EDITOR_PAGE);
    }
  } else if (t === "list" || t === "graph") {
    push(app, EDITOR_PAGE);
  }
  app.setFocus(NOTE);
}

export function open(app: App, id: string): Command[] {
  if (app.note !== null && app.note.id === id) {
    showEditor(app);
    return [];
  }
  if (!app.notes.some((n) => n.id === id)) {
    return [];
  }
  if (isTop(app, "editor")) {
    session.leavingFor(app, id);
  }
  const commands = closeNote(app);
  app.note = makeOpen(app, id);
  showEditor(app);
  app.syncViewport();
  restorePosition(app);
  app.notice = null;
  commands.push(...editorOpened(app));
  return commands;
}

function editorOpened(app: App): Command[] {
  session.adopt(app);
  const open = app.note;
  if (open === null) {
    return [];
  }
  const commands: Command[] = [{ t: "refreshClipboard" }];
  if (!open.editor.hasHistory()) {
    commands.push(store({ t: "loadUndo", id: open.id }));
  }
  return commands;
}

export function beforeShow(app: App): void {
  session.park(app);
  rememberPosition(app);
  if (app.note !== null) {
    park(app.shell, app.note);
  }
}

export function afterShow(app: App): Command[] {
  showEditor(app);
  restorePosition(app);
  return editorOpened(app);
}

export function trash(app: App, id: string): Command[] {
  const commands: Command[] = [];
  if (app.note !== null && app.note.id === id) {
    while (has(app, EDITOR_PAGE)) {
      commands.push(...back(app));
    }
  }
  session.forget(app, id);
  commands.push(store({ t: "trash", id }));
  return commands;
}

export { positionsSetting, STATE_KEYS };
