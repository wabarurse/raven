import type { App } from "../app";
import type { Command } from "../event";
import { ATTACH_DIALOG, ATTACH_VIEWER } from "../screens/ids";
import { pageScreen, top, viewerOpen } from "../shell/pages";
import { cleanPath } from "./paths";
import { kindOf, type Dialog } from "./state";
import * as viewer from "./viewer";
import { insertFile } from "./insert";

export const ATTACH_TITLE = "attach files";
export const SAVE_TITLE = "save as";
export const RENAME_TITLE = "rename attachment";
export const REUSE_TITLE = "reuse attachment";
export const SEARCH_PLACEHOLDER = "search attachments\u2026";
export const NO_MATCH = "no matching attachments";
export const NOTHING_YET = "photos, videos and pdfs you import appear here.";
export const EXISTS = "a file is already there \u2014 enter replaces it";
export const ACTIONS = ["open", "rename", "save original", "delete"];
export const CATALOG_ACTIONS = ["open", "rename", "save original"];
export const CATALOG_TITLE = "attachments";

function actionsOf(d: { catalog: boolean }): string[] {
  return d.catalog ? CATALOG_ACTIONS : ACTIONS;
}

export function title(d: Dialog): string {
  switch (d.t) {
    case "attach":
      return ATTACH_TITLE;
    case "save":
      return SAVE_TITLE;
    case "rename":
      return RENAME_TITLE;
    case "picker":
      return d.note === "" ? CATALOG_TITLE : REUSE_TITLE;
    case "actions":
      return d.name;
    case "find":
      return "find in pdf";
  }
}

export function field(d: Dialog): string | null {
  switch (d.t) {
    case "attach":
    case "save":
      return d.path;
    case "rename":
      return d.name;
    case "picker":
    case "find":
      return d.query;
    case "actions":
      return null;
  }
}

function setField(d: Dialog, value: string): void {
  if (d.t === "attach" || d.t === "save") {
    d.path = value;
  } else if (d.t === "rename") {
    d.name = value;
  } else if (d.t === "picker" || d.t === "find") {
    d.query = value;
  }
}

export function hint(d: Dialog): string {
  const hints: Record<Dialog["t"], string> = {
    attach: "enter attach \u00b7 tab complete \u00b7 esc cancel",
    save: "enter save \u00b7 tab complete \u00b7 esc cancel",
    rename: "enter save \u00b7 esc cancel",
    picker: "enter insert \u00b7 esc cancel",
    actions: "enter choose \u00b7 esc cancel",
    find: "enter next \u00b7 esc close",
  };
  return hints[d.t];
}

export function open(app: App, dialog: Dialog): void {
  if (app.focus !== ATTACH_DIALOG) {
    app.attach.dialogReturn = app.focus;
  }
  app.attach.dialog = dialog;
  app.focus = ATTACH_DIALOG;
}

export function close(app: App): void {
  if (app.attach.dialog === null) {
    return;
  }
  app.attach.dialog = null;
  const back = app.attach.dialogReturn;
  if (back === ATTACH_VIEWER && viewerOpen(app)) {
    app.focus = back;
  } else {
    app.focus = pageScreen(top(app));
    app.setFocus(back);
  }
}

export function list(app: App, d: Dialog): [string, string][] {
  switch (d.t) {
    case "picker":
      return app.attach.listedFiles(d.query).map((f) => [f.name, kindOf(f)]);
    case "actions":
      return actionsOf(d).map((a) => [a, ""]);
    case "attach":
    case "save":
      return d.hints.map((h) => [h, ""]);
    default:
      return [];
  }
}

export function selected(d: Dialog): number | null {
  return d.t === "picker" || d.t === "actions" ? d.selected : null;
}

export function message(app: App, d: Dialog): [string, boolean] | null {
  if (d.t === "rename" && d.error !== null) {
    return [d.error, true];
  }
  if (d.t === "save" && d.exists) {
    return [EXISTS, true];
  }
  if (d.t === "picker" && app.attach.listedFiles(d.query).length === 0) {
    return [d.query === "" ? NOTHING_YET : NO_MATCH, false];
  }
  return null;
}

function rememberDir(path: string): string | null {
  const slash = path.lastIndexOf("/");
  return slash < 0 ? null : path.slice(0, slash + 1);
}

export function accept(app: App): Command[] {
  const d = app.attach.dialog;
  if (d === null) {
    return [];
  }
  switch (d.t) {
    case "attach": {
      const path = d.path.trim();
      if (path === "" || path.endsWith("/")) {
        return [];
      }
      const dir = rememberDir(path);
      if (dir !== null) {
        app.attach.attachDir = dir;
      }
      close(app);
      return [{ t: "files", request: { t: "attach", note: d.note, paths: [path], base: app.sync.server, pasted: null } }];
    }
    case "save": {
      const path = d.path.trim();
      if (path === "") {
        return [];
      }
      const dir = rememberDir(path);
      if (dir !== null) {
        app.attach.saveDir = dir.replace(/\/+$/u, "");
      }
      app.attach.lastSave = [d.src, d.name];
      close(app);
      return [{ t: "files", request: { t: "save", src: d.src, name: d.name, path, replace: d.exists } }];
    }
    case "rename":
      return [{ t: "files", request: { t: "rename", id: d.id, name: d.name } }];
    case "picker": {
      const file = app.attach.listedFiles(d.query)[d.selected];
      if (file === undefined) {
        return [];
      }
      close(app);
      if (d.note === "") {
        open(app, { t: "actions", id: file.id, name: file.name, selected: 0, catalog: true });
        return [];
      }
      return insertFile(app, d.note, file.id);
    }
    case "actions": {
      close(app);
      const action = actionsOf(d)[d.selected];
      if (action === "open") {
        return viewer.openFile(app, d.id);
      }
      if (action === "rename") {
        return rename(app, d.id);
      }
      if (action === "save original") {
        return saveFile(app, d.id);
      }
      return action === "delete" ? [{ t: "files", request: { t: "delete", id: d.id } }] : [];
    }
    case "find":
      return viewer.findNext(app);
  }
}

export function cancel(app: App): Command[] {
  if (app.attach.dialog !== null && app.attach.dialog.t === "find") {
    viewer.closeFind(app);
  }
  close(app);
  return [];
}

export function step(app: App, by: number): Command[] {
  const d = app.attach.dialog;
  if (d === null) {
    return [];
  }
  const count = list(app, d).length;
  if ((d.t === "picker" || d.t === "actions") && count > 0) {
    d.selected = Math.min(Math.max(0, d.selected + by), count - 1);
  }
  return [];
}

function fieldChanged(app: App): void {
  const d = app.attach.dialog;
  if (d === null) {
    return;
  }
  if (d.t === "picker") {
    d.selected = 0;
  } else if (d.t === "attach") {
    d.hints = [];
  } else if (d.t === "save") {
    d.hints = [];
    d.exists = false;
  } else if (d.t === "rename") {
    d.error = null;
  } else if (d.t === "find") {
    viewer.setQuery(app, d.query);
  }
}

export function erase(app: App): Command[] {
  const d = app.attach.dialog;
  const f = d === null ? null : field(d);
  if (d !== null && f !== null) {
    setField(d, [...f].slice(0, -1).join(""));
    fieldChanged(app);
  }
  return [];
}

function isControl(c: string): boolean {
  const n = c.codePointAt(0) ?? 0;
  return n < 0x20 || (n >= 0x7f && n < 0xa0);
}

export function typeText(app: App, text: string): Command[] {
  const typed = [...text].filter((c) => !isControl(c)).join("");
  const d = app.attach.dialog;
  if (d === null) {
    return [];
  }
  const f = field(d);
  if (f === null || typed === "") {
    return [];
  }
  const pathField = d.t === "attach" || d.t === "save";
  const pasted = cleanPath(typed);
  const rooted = (p: string): boolean => p.startsWith("/") || p.startsWith("~");
  if (pathField && [...typed].length > 1 && rooted(pasted)) {
    setField(d, pasted);
  } else if (pathField && f.endsWith("/") && rooted(typed)) {
    setField(d, typed);
  } else {
    setField(d, f + typed);
  }
  fieldChanged(app);
  return [];
}

export function complete(app: App): Command[] {
  const d = app.attach.dialog;
  if (d !== null && (d.t === "attach" || d.t === "save")) {
    return [{ t: "files", request: { t: "complete", typed: d.path } }];
  }
  return [];
}

export function completed(app: App, typed: string, done: string, candidates: string[]): void {
  const d = app.attach.dialog;
  if (d !== null && (d.t === "attach" || d.t === "save") && d.path === typed) {
    d.path = done;
    d.hints = candidates.length > 1 ? candidates : [];
  }
}

export function rename(app: App, id: string): Command[] {
  const file = app.attach.file(id);
  if (file !== null) {
    open(app, { t: "rename", id: file.id, name: file.name, error: null });
  }
  return [];
}

export function save(app: App, src: string, name: string): Command[] {
  const dir = app.attach.saveDir.replace(/\/+$/u, "");
  const path = dir === "" ? `/${name}` : `${dir}/${name}`;
  open(app, { t: "save", src, name, path, exists: false, hints: [] });
  return [];
}

export function saveFile(app: App, id: string): Command[] {
  const file = app.attach.file(id);
  return file === null ? [] : save(app, `file:${id}`, file.name);
}

export function actions(app: App, id: string): Command[] {
  const file = app.attach.file(id);
  if (file !== null) {
    open(app, { t: "actions", id: file.id, name: file.name, selected: 0, catalog: false });
  }
  return [];
}

export function askReplace(app: App, typed: string): void {
  const last = app.attach.lastSave;
  if (last !== null) {
    open(app, { t: "save", src: last[0], name: last[1], path: typed, exists: true, hints: [] });
  }
}

export function catalog(app: App): Command[] {
  open(app, { t: "picker", note: "", query: "", selected: 0 });
  return [];
}
