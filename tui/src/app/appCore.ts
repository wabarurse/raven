import type { Action } from "../core/editor/types";
import type { Frame } from "../view/frame";
import { shortenTitle } from "./apply";
import type { App } from "./app";
import type { Command } from "./event";
import { title as hnoteTitle } from "./hnotes/flow";
import { nextDeadline as hnotesDeadline } from "./hnotes/update";
import type { KeyMode } from "./keymap/types";
import { deadline as lockDeadline } from "./notelock";
import { nextDeadline as refineDeadline } from "./refine/flow";
import { afterEdit } from "./screens/complete";
import { LIST, NOTE, type ScreenId } from "./screens/ids";
import { areas, chrome } from "./screens/noteLayout";
import { follow } from "./screens/note";
import type { Open } from "./screens/open";
import { findScreen } from "./screens/registry";
import { regions } from "./shell/layout";
import { render as renderOverlay } from "./shell/overlay";
import { afterShow, beforeShow, isTop, top, viewerOpen } from "./shell/pages";
import { nextDeadline as shellDeadline } from "./shell/update";
import { keyMode, mode as vimMode } from "./vim/session";

export { update } from "./appEvents";

export function view(app: App, frame: Frame): void {
  const area = frame.area();
  app.size = [area.width, area.height];
  const layout = app.layout();
  for (const [id, region] of regions(layout)) {
    findScreen(id).render(app, frame, region);
  }
  renderOverlay(app, frame, layout.page);
  app.attachHooks.dialogRender(app, frame, area);
  app.theme.fit(frame.buffer);
  app.needsDrawFlag = false;
}

export function windowTitle(app: App): string {
  const noteTitle = (): string | null => (app.note === null ? null : app.note.title === "" ? "untitled" : app.note.title);
  const p = top(app);
  let subject: string | null = null;
  if (p.t === "editor") {
    subject = noteTitle();
  } else if (p.t === "hnote") {
    subject = hnoteTitle(app, p.id);
  } else if (p.t === "viewer") {
    subject = noteTitle() ?? (app.attach.viewer === null ? null : app.attach.viewer.name);
  }
  return subject === null ? "raven" : `raven \u00b7 ${shortenTitle(subject)}`;
}

export function mode(app: App): KeyMode {
  if (isTop(app, "editor")) {
    return keyMode(vimMode(app));
  }
  if (viewerOpen(app) && app.attach.viewer !== null && app.attach.viewer.anchor !== null) {
    return "visual";
  }
  return "normal";
}

export function nextDeadline(app: App): number | null {
  const all = [app.autosaveDeadline(), app.sync.nextDeadline(), shellDeadline(app), refineDeadline(app), hnotesDeadline(app), lockDeadline(app)];
  const set = all.filter((n): n is number => n !== null);
  return set.length === 0 ? null : Math.min(...set);
}

export function setFocus(app: App, screen: ScreenId): void {
  let reachable: boolean;
  if (screen === NOTE) {
    reachable = app.note !== null;
  } else if (screen === LIST) {
    reachable = isTop(app, "list");
  } else {
    reachable = findScreen(screen).context !== null;
  }
  if (reachable) {
    app.focus = screen;
  }
}

export function show(app: App, open: Open): Command[] {
  beforeShow(app);
  open.editor.setMode(app.modes.get(open.id) ?? "live");
  app.note = open;
  app.notice = null;
  app.setFocus(NOTE);
  app.syncViewport();
  return afterShow(app);
}

export function edit(app: App, action: Action, edits: boolean): Command[] {
  const now = app.now;
  if (app.note === null) {
    return [];
  }
  const group = edits ? app.vim.engine.hostGroup() : null;
  const open = app.note;
  const typed = action.t === "insert" || action.t === "backspace";
  if (group !== null) {
    open.editor.beginGroup(group);
  }
  const outcome = open.editor.applyAction(action, now);
  if (group !== null) {
    open.editor.endGroup();
  }
  if (outcome.changed) {
    open.dirtyAt = now;
  }
  afterEdit(app, typed);
  const commands: Command[] = outcome.clipboard === null ? [] : [{ t: "copy", text: outcome.clipboard }];
  if (outcome.follow !== null) {
    commands.push(...follow(app, outcome.follow));
  }
  return commands;
}

export function flushDraft(app: App): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  open.dirtyAt = null;
  if (!open.isUnsaved()) {
    return [];
  }
  app.nextSeq += 1;
  open.inFlight = [app.nextSeq, open.editor.revision()];
  const commands: Command[] = [{ t: "store", request: { t: "save", id: open.id, content: open.editor.text(), seq: app.nextSeq } }];
  const bytes = open.editor.historyFile();
  if (bytes !== null) {
    commands.push({ t: "store", request: { t: "saveUndo", id: open.id, bytes } });
  }
  return commands;
}

export function syncViewport(app: App): void {
  const text = areas(app.layout().note, chrome(app)).text;
  const open = app.note;
  if (open !== null && text.width >= 2 && text.height >= 1) {
    open.editor.setViewport(text.width, text.height);
    open.editor.setScrollPastEnd(true);
    if (open.editor.scrolloff() !== app.vim.scrolloff) {
      open.editor.setScrolloff(app.vim.scrolloff);
    }
  }
}
