import { hnoteLabel } from "../../net/remote";
import type { App } from "../app";
import { store, type Command } from "../event";
import { bookmark as bookmarkHnote, open as openHnote, refetchList } from "../hnotes/flow";
import { back, isTop, trash } from "../shell/pages";
import type { Confirm } from "../shell/state";
import * as toast from "../shell/toast";
import { discard } from "../vim/appKeys";
import { fold, hnoteAt, isHeader, noteAt, rebuild, setMode, showBookmarks } from "./list";

export const MOVED_TO_TRASH = "moved to trash · u to undo";

export function shownTitle(title: string): string {
  return title === "" ? "untitled" : title;
}

export function activate(app: App): Command[] {
  if (app.shell.loadError !== null && !app.loaded && app.list.mode === "notes") {
    return [store({ t: "load" })];
  }
  const row = app.list.selected;
  if (isHeader(app, row)) {
    return fold(app, "open");
  }
  if (app.list.mode === "notes") {
    const note = noteAt(app, row);
    if (note === null) {
      return [];
    }
    app.list.backlinks = null;
    const commands = app.openNote(note.id);
    rebuild(app, note.id, false);
    return commands;
  }
  if (app.list.mode === "hnotes") {
    if (!app.hnotes.loaded() && app.hnotes.error !== null) {
      return refetchList(app);
    }
    const h = hnoteAt(app, row);
    return h === null ? [] : openHnote(app, h.id);
  }
  const note = noteAt(app, row);
  if (note === null) {
    return [];
  }
  toast.success(app, `restored ${shownTitle(note.title)}`);
  app.sync.localWrite(app.now);
  return [store({ t: "restore", id: note.id })];
}

export function showBacklinks(app: App, id: string): Command[] {
  const sources = new Set(
    app.index
      .references()
      .filter((r) => r.targetId === id && r.sourceId !== id)
      .map((r) => r.sourceId),
  );
  if (sources.size === 0) {
    toast.info(app, "no notes link here");
    return [];
  }
  const title = app.notes.find((n) => n.id === id)?.title ?? "";
  const commands: Command[] = [];
  while (!isTop(app, "list")) {
    commands.push(...back(app));
  }
  setMode(app, "notes");
  const count = sources.size;
  app.list.backlinks = { id, title, sources };
  app.list.filter = "";
  rebuild(app, null, true);
  app.list.select(0);
  toast.info(app, `${count} linking to ${shownTitle(title)} · q back`);
  return commands;
}

export function leaveBacklinks(app: App): Command[] {
  const backlinks = app.list.backlinks;
  if (backlinks === null) {
    return [];
  }
  app.list.backlinks = null;
  rebuild(app, backlinks.id, true);
  return app.openNote(backlinks.id);
}

export function trashed(app: App, id: string): void {
  app.list.trashed.push(id);
  toast.info(app, MOVED_TO_TRASH);
}

export function trashSelected(app: App): Command[] {
  const row = app.list.selected;
  if (app.list.mode === "notes") {
    const note = noteAt(app, row);
    if (note === null) {
      return [];
    }
    const commands = trash(app, note.id);
    trashed(app, note.id);
    app.sync.localWrite(app.now);
    return commands;
  }
  if (app.list.mode === "trash") {
    const note = noteAt(app, row);
    if (note !== null) {
      app.shell.confirm = { t: "deleteForever", id: note.id, title: shownTitle(note.title) };
    }
    return [];
  }
  toast.info(app, "hnotes are view only");
  return [];
}

export function confirmed(app: App, confirm: Confirm): Command[] {
  if (confirm.t === "deleteForever") {
    toast.success(app, `deleted ${confirm.title} forever`);
    return [store({ t: "deleteForever", id: confirm.id })];
  }
  return discard(app);
}

export function undoTrash(app: App): Command[] {
  const id = app.list.trashed.pop();
  if (id === undefined) {
    toast.info(app, "nothing to undo");
    return [];
  }
  toast.success(app, "restored from trash");
  app.sync.localWrite(app.now);
  if (app.list.mode === "notes") {
    app.list.remembered.set("notes", id);
  }
  app.selectWhenListed = id;
  return [store({ t: "restore", id })];
}

export function copyLink(app: App): Command[] {
  let title: string | null = null;
  if (app.list.mode === "hnotes") {
    const h = hnoteAt(app, app.list.selected);
    title = h === null ? null : hnoteLabel(h);
  } else {
    const n = noteAt(app, app.list.selected);
    title = n === null ? null : n.title;
  }
  if (title === null) {
    return [];
  }
  const link = `[[${shownTitle(title)}]]`;
  toast.success(app, `copied ${link}`);
  return [{ t: "copy", text: link }];
}

export function toggleBookmark(app: App): Command[] {
  const row = app.list.selected;
  if (app.list.mode === "hnotes") {
    const h = hnoteAt(app, row);
    return h === null ? [] : bookmarkHnote(h.id, !h.isPinned);
  }
  if (app.list.mode !== "notes") {
    return [];
  }
  const note = noteAt(app, row);
  if (note === null) {
    return [];
  }
  return [store({ t: "bookmark", id: note.id, on: !note.isBookmarked })];
}

export function quit(app: App): Command[] {
  if (app.list.backlinks !== null) {
    return leaveBacklinks(app);
  }
  if (app.list.bookmarksOnly) {
    showBookmarks(app, false);
    return [];
  }
  if (app.list.mode === "trash") {
    setMode(app, "notes");
    return [];
  }
  return app.quit();
}
