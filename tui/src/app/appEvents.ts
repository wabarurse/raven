import type { App } from "./app";
import { onStore } from "./appStore";
import { afterUpdate as exportAfterUpdate, onEvent as exportEvent } from "./export";
import type { Command, Event, MouseEvent } from "./event";
import { afterUpdate as headingsAfterUpdate } from "./headings";
import { focusGained, onEvent as hnotesEvent } from "./hnotes/update";
import { onEvent as linksEvent } from "./links";
import { afterUpdate as remoteHnotesAfterUpdate } from "./hnotes/update";
import type { KeyEvent } from "./keys";
import { fromEvent, resolveIn } from "./keymap";
import type { Context } from "./keymap/types";
import { afterUpdate as lockAfterUpdate } from "./notelock";
import { keyContext as refineContext } from "./refine/flow";
import { afterUpdate as refineAfterUpdate, onEvent as refineEvent } from "./refine/update";
import { isOpen as completionOpen, settle as completionSettle } from "./screens/complete";
import { ATTACH_VIEWER, NOTE } from "./screens/ids";
import { confirmed } from "./screens/listActions";
import { indexChanged } from "./screens/note";
import { findScreen } from "./screens/registry";
import { settle as titleSettle } from "./screens/title";
import { regions } from "./shell/layout";
import { mouse as overlayMouse } from "./shell/overlay";
import { viewerOpen } from "./shell/pages";
import { noPending } from "./shell/state";
import * as toast from "./shell/toast";
import { afterUpdate as shellAfterUpdate } from "./shell/update";
import { onSyncEvent } from "./syncEvents";
import { onKey as vimKey } from "./vim/keys";
import { afterUpdate as vimAfterUpdate } from "./vim/session";
import { onIndex } from "./appStore";

export const COPY_FAILED = "could not copy: the clipboard did not take it";

export function update(app: App, event: Event, now: number): Command[] {
  app.now = now;
  app.drewBefore = app.needsDrawFlag;
  app.needsDrawFlag = true;
  const commands = dispatch(app, event, now);
  refineAfterUpdate(app, commands);
  exportAfterUpdate(app);
  commands.push(...titleSettle(app));
  completionSettle(app);
  shellAfterUpdate(app, commands);
  app.attachHooks.graphAfterUpdate(app, commands);
  indexChanged(app);
  app.attachHooks.afterUpdate(app, commands);
  headingsAfterUpdate(app);
  remoteHnotesAfterUpdate(app, commands);
  vimAfterUpdate(app, commands);
  lockAfterUpdate(app, commands);
  return commands;
}

function dispatch(app: App, event: Event, now: number): Command[] {
  switch (event.t) {
    case "key":
      return onKey(app, event.key);
    case "mouse":
      return onMouse(app, event.mouse);
    case "paste":
      return app.attachHooks.paste(app, event.text) ?? findScreen(app.focus).text(app, event.text);
    case "clipboard": {
      const wanted = app.vim.pasteWanted;
      app.vim.pasteWanted = false;
      app.vim.clipboardRead(event.text);
      if (event.text !== null && wanted && app.focus === NOTE) {
        return findScreen(NOTE).text(app, event.text);
      }
      app.nothingChanged();
      return [];
    }
    case "resize":
      app.size = [event.width, event.height];
      app.syncViewport();
      return [];
    case "tick": {
      const deadline = app.autosaveDeadline();
      const autosave = deadline !== null && now >= deadline;
      const commands = autosave ? app.flushDraft() : [];
      const [changed, sync] = app.sync.tick(now);
      commands.push(...sync);
      if (!autosave && !changed) {
        app.nothingChanged();
      }
      return commands;
    }
    case "store":
      return onStore(app, event.event);
    case "sync": {
      const commands = app.attachHooks.onSync(app, event.event);
      commands.push(...onSyncEvent(app, event.event));
      return commands;
    }
    case "index":
      return onIndex(app, event.event);
    case "notice":
      app.notice = event.text;
      return [];
    case "copyFailed":
      app.shell.toasts = [];
      toast.error(app, COPY_FAILED);
      return [];
    case "refine":
      return refineEvent(app, event.event);
    case "export":
      return exportEvent(app, event.event);
    case "remote":
      return hnotesEvent(app, event.event) ?? linksEvent(app, event.event) ?? [];
    case "focusGained": {
      const commands = focusGained(app);
      commands.push({ t: "refreshClipboard" });
      return commands;
    }
    case "terminate":
      return app.quit();
    case "files":
    case "graph": {
      const handled = app.attachHooks.extraEvent(app, event);
      if (handled === null) {
        app.nothingChanged();
        return [];
      }
      return handled;
    }
  }
}

function isDigit(c: string): boolean {
  return c >= "0" && c <= "9" && c.length === 1;
}

function onKey(app: App, key: KeyEvent): Command[] {
  if (key.kind === "release") {
    app.nothingChanged();
    return [];
  }
  const confirm = app.shell.confirm;
  if (confirm !== null) {
    app.shell.confirm = null;
    const yes = key.code.t === "char" && (key.code.c === "y" || key.code.c === "Y") && !key.mods.ctrl;
    return yes ? confirmed(app, confirm) : [];
  }
  app.shell.toasts = [];
  const vim = vimKey(app, key);
  if (vim !== null) {
    return vim;
  }
  const focused = findScreen(app.focus);
  const own: Context = focused.context ?? "global";
  const contexts: Context[] = [];
  if (completionOpen(app)) {
    contexts.push("completion");
  }
  contexts.push(...refineContext(app), own, "global");
  const mode = app.mode();
  const chord = fromEvent(key);
  const pageContext = own === "list" || own === "viewer" || own === "hnote";
  const pendingKey = app.shell.pending.key;
  if (pageContext && pendingKey === null && !chord.ctrl && !chord.alt && chord.code.t === "char" && isDigit(chord.code.c) && (chord.code.c !== "0" || app.shell.pending.count !== null)) {
    const count = app.shell.pending.count ?? 0;
    app.shell.pending.count = Math.min(count * 10 + Number(chord.code.c), 99_999);
    return [];
  }
  app.shell.pending.key = null;
  const r = resolveIn(contexts, mode, pendingKey, key);
  if (r.t === "row") {
    const target = r.row.target;
    const commands = target.t === "command" ? app.runCommand(target.id) : app.edit(target.action);
    app.shell.pending.count = null;
    return commands;
  }
  if (r.t === "pending") {
    app.shell.pending.key = r.chord;
    return [];
  }
  if (pendingKey !== null || pageContext) {
    if (pendingKey === null && app.shell.pending.count === null) {
      app.nothingChanged();
    }
    app.shell.pending = noPending();
    return [];
  }
  if (chord.code.t === "char" && !chord.ctrl && !chord.alt) {
    return focused.text(app, chord.code.c);
  }
  app.nothingChanged();
  return [];
}

function onMouse(app: App, mouse: MouseEvent): Command[] {
  if (viewerOpen(app)) {
    if (mouse.kind.t === "moved") {
      app.nothingChanged();
      return [];
    }
    return findScreen(ATTACH_VIEWER).mouse(app, mouse, { x: 0, y: 0, width: app.size[0], height: app.size[1] });
  }
  if (mouse.kind.t !== "moved") {
    const dialog = app.attachHooks.dialogMouse(app, mouse);
    if (dialog !== null) {
      return dialog;
    }
    const overlay = overlayMouse(app, mouse);
    if (overlay !== null) {
      return overlay;
    }
  }
  const layout = app.layout();
  const all = regions(layout);
  const inside = (r: { x: number; y: number; width: number; height: number }): boolean => mouse.column >= r.x && mouse.column < r.x + r.width && mouse.row >= r.y && mouse.row < r.y + r.height;
  const under = all.find(([, r]) => inside(r)) ?? null;
  const owned = (): [typeof all[number][0], typeof all[number][1]] | null => all.find(([id]) => id === app.pointerOwner) ?? null;
  let target = under;
  const k = mouse.kind;
  if (k.t === "down") {
    app.pointerOwner = under === null ? null : under[0];
  } else if (k.t === "drag") {
    target = owned();
  } else if (k.t === "up") {
    target = owned();
    app.pointerOwner = null;
  } else if (k.t === "moved") {
    if (!app.attachHooks.graphHover(app, mouse)) {
      app.nothingChanged();
    }
    target = null;
  }
  return target === null ? [] : findScreen(target[0]).mouse(app, mouse, target[1]);
}

