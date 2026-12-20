import { shareIcon } from "../core/icons";
import { shareBase } from "../net/server";
import { LINK_COPIED, LINK_COPY_FAILED, openNoteLink, shareNoteUrl, type LinkToast } from "../core/shareLinks";
import type { App } from "./app";
import { store, type Command } from "./event";
import { openPrompt } from "./export";
import { noteAt } from "./screens/list";
import { top } from "./shell/pages";
import { closePopup, openPopup } from "./shell/update";
import * as toast from "./shell/toast";

export const COPY_NOT_PUBLIC = "this note is private. make it public to copy its link.";

export function mark(isPublic: boolean): string {
  return shareIcon(isPublic);
}

export type Menu = { id: string; selected: number };

export type Item = "makePublic" | "makePrivate" | "openInBrowser" | "exportPdf";

export function itemLabel(item: Item): string {
  switch (item) {
    case "makePublic":
      return "make public";
    case "makePrivate":
      return "make private";
    case "openInBrowser":
      return "open in browser";
    case "exportPdf":
      return "export as pdf…";
  }
}

export function itemKey(item: Item): string {
  return item === "openInBrowser" ? "o" : item === "exportPdf" ? "e" : "p";
}

export function items(isPublic: boolean): Item[] {
  return isPublic ? ["makePrivate", "openInBrowser", "exportPdf"] : ["makePublic", "exportPdf"];
}

export function isPublicNote(app: App, id: string): boolean {
  return app.notes.some((n) => n.id === id && n.isPublic);
}

function target(app: App): string | null {
  const p = top(app);
  if (p.t === "editor") {
    return app.note === null ? null : app.note.id;
  }
  if (p.t === "list" && app.list.mode === "notes") {
    const n = noteAt(app, app.list.selected);
    return n === null ? null : n.id;
  }
  return null;
}

export function openMenu(app: App): Command[] {
  const id = target(app);
  if (id === null) {
    toast.info(app, "share settings are for a note: open one, or pick a note row");
    return [];
  }
  openPopup(app, { t: "share", menu: { id, selected: 0 } });
  return [];
}

export function menu(app: App): Menu | null {
  const p = app.shell.popup;
  return p !== null && p.t === "share" ? p.menu : null;
}

export function step(app: App, by: number): void {
  const m = menu(app);
  if (m === null) {
    return;
  }
  const count = items(isPublicNote(app, m.id)).length;
  m.selected = Math.min(Math.max(m.selected + by, 0), count - 1);
}

export function accept(app: App): Command[] {
  const m = menu(app);
  if (m === null) {
    return [];
  }
  const list = items(isPublicNote(app, m.id));
  const item = list[Math.min(m.selected, list.length - 1)];
  return item === undefined ? [] : run(app, m.id, item);
}

export function typed(app: App, text: string): Command[] {
  const m = menu(app);
  if (m === null) {
    return [];
  }
  if (text === "j") {
    step(app, 1);
  } else if (text === "k") {
    step(app, -1);
  } else if (text === "q" || text === "S") {
    closePopup(app);
  } else {
    const item = items(isPublicNote(app, m.id)).find((i) => text.startsWith(itemKey(i)));
    if (item !== undefined) {
      return run(app, m.id, item);
    }
  }
  return [];
}

export function run(app: App, id: string, item: Item): Command[] {
  if (item === "makePublic" || item === "makePrivate") {
    const commands = setPublic(app, id, item === "makePublic");
    const m = menu(app);
    if (m !== null) {
      m.selected = 0;
    }
    return commands;
  }
  closePopup(app);
  return item === "openInBrowser" ? openNoteInBrowser(app, id) : exportNote(app, id);
}

export function setPublic(app: App, id: string, on: boolean): Command[] {
  if (isPublicNote(app, id) === on) {
    toast.info(app, on ? "the note is public already" : "the note is private already");
    return [];
  }
  app.sync.localWrite(app.now);
  toast.success(app, on ? "the note is public" : "the note is private");
  return [store({ t: "setPublic", id, on })];
}

function exportNote(app: App, id: string): Command[] {
  const commands: Command[] = [];
  if (app.note === null || app.note.id !== id) {
    commands.push(...app.openNote(id));
  }
  commands.push(...openPrompt(app));
  return commands;
}

function focused(app: App): [string, boolean] | null {
  return app.note === null ? null : [app.note.id, isPublicNote(app, app.note.id)];
}

export function togglePublic(app: App): Command[] {
  const f = focused(app);
  if (f === null) {
    return [];
  }
  app.sync.localWrite(app.now);
  return [store({ t: "setPublic", id: f[0], on: !f[1] })];
}

function say(app: App, said: LinkToast | null): void {
  if (said !== null) {
    if (said.kind === "error") {
      toast.error(app, said.message);
    } else {
      toast.success(app, said.message);
    }
  }
}

export function openInBrowser(app: App): Command[] {
  const f = focused(app);
  return f === null ? [] : openNoteInBrowser(app, f[0]);
}

function openNoteInBrowser(app: App, id: string): Command[] {
  const isPublic = isPublicNote(app, id);
  const commands = app.note !== null && app.note.id === id ? app.flushDraft() : [];
  const base = app.sync.server === "" ? "" : shareBase(app.sync.server);
  const opened: string[] = [];
  const said = openNoteLink(id, isPublic, base, (url) => {
    if (base === "") {
      return false;
    }
    opened.push(url);
    return true;
  });
  say(app, said);
  commands.push(...opened.map((url): Command => ({ t: "openUrl", url })));
  return commands;
}

export function copyLink(app: App): Command[] {
  const f = focused(app);
  if (f === null) {
    return [];
  }
  if (!f[1]) {
    toast.error(app, COPY_NOT_PUBLIC);
    return [];
  }
  const base = app.sync.server === "" ? "" : shareBase(app.sync.server);
  if (base === "") {
    toast.error(app, LINK_COPY_FAILED);
    return [];
  }
  toast.success(app, LINK_COPIED);
  return [{ t: "copy", text: shareNoteUrl(f[0], base) }];
}

