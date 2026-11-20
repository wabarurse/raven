import type { Note } from "../../core/knowledge";
import { STATE_KEYS } from "../../store/state";
import type { App } from "../app";
import { store, type Command, type StoreEvent } from "../event";
import { POPUP } from "../screens/ids";
import { rebuild } from "../screens/list";
import type { Open } from "../screens/open";
import { isTop, pageScreen, pop, positionsSetting, rememberPosition, top } from "./pages";
import type { Popup } from "./state";
import * as toast from "./toast";

export function afterUpdate(app: App, commands: Command[]): void {
  if (app.shell.popup !== null && app.focus !== POPUP) {
    const focus = app.focus;
    closePopup(app);
    app.focus = focus;
  }
  if (isTop(app, "editor") && app.note === null) {
    pop(app);
    app.focus = pageScreen(top(app));
  }
  const now = app.now;
  const before = app.shell.toasts.length;
  app.shell.toasts = app.shell.toasts.filter((t) => t.until > now);
  if (app.shell.toasts.length !== before) {
    app.requestDraw();
  }
  if (app.quitting) {
    rememberPosition(app);
  }
  if (app.shell.positionsDirty) {
    app.shell.positionsDirty = false;
    const value = positionsSetting(app.shell.positions);
    const quitAt = commands.findIndex((c) => c.t === "quit");
    const at = quitAt === -1 ? commands.length : quitAt;
    commands.splice(at, 0, { t: "saveSetting", key: STATE_KEYS.NOTES_POSITIONS, value });
  }
}

export function nextDeadline(app: App): number | null {
  if (app.shell.toasts.length === 0) {
    return null;
  }
  return Math.min(...app.shell.toasts.map((t) => t.until));
}

function inFlightIs(open: Open, id: string, seq: number): boolean {
  return open.id === id && open.inFlight !== null && open.inFlight[0] === seq;
}

export function storeEvent(app: App, event: StoreEvent): Open | null {
  if (event.t === "failed") {
    if (app.loaded) {
      toast.error(app, event.error);
    } else {
      app.shell.loadError = event.error;
    }
  } else if (event.t === "notes") {
    app.shell.loadError = null;
  } else if (event.t === "saved") {
    app.shell.leaving = app.shell.leaving.filter((open) => !inFlightIs(open, event.id, event.seq));
  } else if (event.t === "saveFailed") {
    const at = app.shell.leaving.findIndex((open) => inFlightIs(open, event.id, event.seq));
    const open = app.shell.leaving[at];
    if (open !== undefined) {
      app.shell.leaving.splice(at, 1);
      const gone = event.error.includes("no longer exists") || !app.notes.some((n) => n.id === open.id);
      if (!gone) {
        toast.error(app, `could not save ${open.title}: ${event.error}`);
      }
      return gone ? open : null;
    }
  }
  return null;
}

export function setTrash(app: App, notes: Note[]): void {
  app.shell.trash = notes;
  rebuild(app, null, false);
}

export function notesChanged(app: App): Command[] {
  const commands: Command[] = [];
  const known = new Set(app.notes.map((n) => n.id));
  const gone = app.shell.leaving.filter((open) => !known.has(open.id));
  app.shell.leaving = app.shell.leaving.filter((open) => known.has(open.id));
  for (const open of gone) {
    const text = open.editor.text();
    if (text !== "") {
      app.shell.quietCopies += 1;
      commands.push(store({ t: "keepCopy", title: open.title, content: text }));
    }
  }
  const trashed = new Set(app.shell.trash.map((n) => n.id));
  const dropped = [...app.shell.positions.keys()].filter((id) => !known.has(id) && !trashed.has(id));
  for (const id of dropped) {
    if (app.shell.positions.delete(id)) {
      app.shell.positionsDirty = true;
    }
  }
  return commands;
}

export function openPopup(app: App, popup: Popup): void {
  if (app.shell.popup === null) {
    app.shell.returnFocus = app.focus;
  }
  app.shell.popup = popup;
  app.focus = POPUP;
}

export function closePopup(app: App): void {
  if (app.shell.popup === null) {
    return;
  }
  app.shell.popup = null;
  const backTo = app.shell.returnFocus ?? pageScreen(top(app));
  app.shell.returnFocus = null;
  app.setFocus(backTo);
  if (app.focus === POPUP) {
    app.focus = pageScreen(top(app));
  }
}
