import { TABLE_MENU } from "../../core/editor/table";
import type { App } from "../app";
import { store, type Command } from "../event";
import { confirm as exportConfirm } from "../export";
import { hnoteOnTop, link as hnoteLink, unlink as hnoteUnlink } from "../hnotes/linking";
import { open as openGraph, openLocal } from "../graph/flow";
import { catalog } from "../attach/dialog";
import { NOTE } from "../screens/ids";
import { setMode as listMode, setSort, showBookmarks } from "../screens/list";
import { SORTS } from "../screens/listState";
import { leaveBacklinks, trashed } from "../screens/listActions";
import { tableMenu, tableMenuAtCursor } from "../screens/note";
import { setPublic } from "../share";
import { back, has, isTop, trash as shellTrash } from "../shell/pages";
import * as toast from "../shell/toast";
import { discard } from "../vim/appKeys";

export type ExSpec = { name: string; min: number; title: string; run: (app: App, args: string, bang: boolean) => Command[] };

function ex(name: string, min: number, title: string, run: (app: App, args: string, bang: boolean) => Command[]): ExSpec {
  return { name, min, title, run };
}

function onNote(app: App, id: string): Command[] {
  if (app.note === null) {
    toast.error(app, "open a note first");
    return [];
  }
  app.setFocus(NOTE);
  return app.runCommand(id);
}

function sortCmd(app: App, args: string): Command[] {
  const want = args.trim();
  if (want === "") {
    app.notice = `sorted by ${app.list.mode === "hnotes" ? app.list.hnoteSort : app.list.sort}`;
    return [];
  }
  const found = SORTS.find((s) => s === want);
  if (found === undefined) {
    toast.error(app, "sort by updated, created or title");
    return [];
  }
  return setSort(app, found);
}

function quit(app: App, _args: string, bang: boolean): Command[] {
  if (bang && isTop(app, "editor")) {
    return discard(app);
  }
  if (isTop(app, "list")) {
    if (app.list.backlinks !== null) {
      return leaveBacklinks(app);
    }
    if (app.list.mode === "trash") {
      listMode(app, "notes");
      return [];
    }
    return app.quit();
  }
  return isTop(app, "viewer") ? app.runCommand("viewer.close") : back(app);
}

function settings(app: App, args: string): Command[] {
  if (args === "") {
    return [{ t: "editSettings" }];
  }
  if (args === "check") {
    const file = app.notice !== null && app.notice.startsWith("settings.toml") ? app.notice : "settings.toml ok";
    const server = app.sync.server === "" ? "no server" : app.sync.server;
    const token = app.sync.token.isEmpty() ? "no api_token" : "api_token set";
    const sync = app.sync.enabled ? app.sync.pill(app.now) : "sync off";
    toast.info(app, `${file} · ${server} · ${token} · ${sync}`);
    return app.runCommand("sync.now");
  }
  toast.error(app, `:settings takes nothing or \`check\`, not “${args}”`);
  return [];
}

function trashCmd(app: App): Command[] {
  const open = app.note;
  if (open !== null && has(app, { t: "editor" })) {
    const commands = shellTrash(app, open.id);
    trashed(app, open.id);
    return commands;
  }
  while (!isTop(app, "list")) {
    back(app);
  }
  listMode(app, "trash");
  return [];
}

function exportCmd(app: App, args: string): Command[] {
  const commands = onNote(app, "note.export_pdf");
  const prompt = app.export.prompt;
  if (args !== "" && prompt !== null) {
    prompt.path = args;
    prompt.selected = false;
    commands.push(...exportConfirm(app));
  }
  return commands;
}

function share(app: App, on: boolean): Command[] {
  if (app.note === null) {
    toast.error(app, "open a note first");
    return [];
  }
  return setPublic(app, app.note.id, on);
}

function table(app: App, args: string): Command[] {
  const open = app.note;
  if (open === null) {
    toast.error(app, "open a note first");
    return [];
  }
  const held = open.tableMenu;
  open.tableMenu = null;
  const menu = held ?? tableMenuAtCursor(app);
  if (menu === null) {
    toast.error(app, "the cursor is not in a table");
    return [];
  }
  if (args === "") {
    toast.info(app, `table: ${menu.items.filter(([, on]) => on).map(([label]) => label).join(" · ")}`);
    return [];
  }
  const item = TABLE_MENU.findIndex((label) => label === args);
  if (item === -1) {
    toast.error(app, `not a table operation: ${args}`);
    return [];
  }
  if (menu.items[item]?.[1] !== true) {
    toast.error(app, `${args} is not possible here`);
    return [];
  }
  app.setFocus(NOTE);
  return tableMenu(app, menu, item);
}

function rename(app: App, args: string): Command[] {
  const open = app.note;
  if (open === null) {
    toast.error(app, "open a note first");
    return [];
  }
  if (args === "") {
    app.setFocus(NOTE);
    return app.runCommand("note.rename");
  }
  open.title = args;
  const commands = app.flushDraft();
  commands.push(store({ t: "rename", id: open.id, title: args }));
  return commands;
}

export { EDITOR_EX } from "./exEditor";

export const CORE_EX: readonly ExSpec[] = [
  ex("quit", 1, "back a page; on the list, quit", quit),
  ex("qall", 2, "quit raven", (app) => app.quit()),
  ex("wq", 2, "save and go back (on the list, quit)", quit),
  ex("xit", 1, "save and go back (on the list, quit)", quit),
  ex("write", 1, "save the note now", (app) => app.flushDraft()),
  ex("sync", 2, "sync now", (app) => app.runCommand("sync.now")),
  ex("settings", 5, "edit settings.toml (`check`: what is in use)", settings),
  ex("bookmarks", 4, "the bookmarked notes (b on a row bookmarks it)", (app) => {
    while (!isTop(app, "list")) {
      back(app);
    }
    showBookmarks(app, true);
    return [];
  }),
  ex("graph", 2, "the graph; in a note, the local graph around it", (app) => {
    const open = app.note;
    if (open !== null && isTop(app, "editor")) {
      return openLocal(app, open.id);
    }
    while (!isTop(app, "list")) {
      back(app);
    }
    return openGraph(app);
  }),
  ex("files", 3, "the attachments: open, rename, save original", (app) => catalog(app)),
  ex("sort", 3, "sort the notes by updated, created or title", sortCmd),
  ex("trash", 2, "the notes in the trash; in a note, trash it", trashCmd),
  ex("help", 1, "the keys of this page", (app) => app.runCommand("help.open")),
  ex("refine", 3, "refine the note (or the selection)", (app) => onNote(app, "note.refine")),
  ex("export", 3, "export the note as pdf (`:export path` at once)", exportCmd),
  ex("share", 2, "the share settings: public / private, open in browser, export pdf", (app) => app.runCommand("note.share")),
  ex("unshare", 3, "make the note private", (app) => share(app, false)),
  ex("link", 2, "copy the note's public link; on a handwritten note, link it to a note (Tab completes)", (app, args) => {
    const hnote = hnoteOnTop(app);
    return hnote === null ? onNote(app, "note.copy_link") : hnoteLink(app, hnote, args);
  }),
  ex("unlink", 3, "on a handwritten note, remove its link to a note (Tab completes)", (app, args) => {
    const hnote = hnoteOnTop(app);
    if (hnote === null) {
      toast.error(app, "open a handwritten note first");
      return [];
    }
    return hnoteUnlink(app, hnote, args);
  }),
  ex("open", 2, "open the note's public page in the browser", (app) => onNote(app, "note.open_in_browser")),
  ex("rename", 3, "rename the note (links to it follow)", rename),
  ex("table", 2, "a table cell's operations: insert / delete / move a row or column, align", table),
  ex("attach", 2, "attach files to the note (a path prompt)", (app) => onNote(app, "note.attach")),
  ex("reuse", 3, "put an attachment already stored in the note", (app) => onNote(app, "note.reuse_attachment")),
];

export { ex };
