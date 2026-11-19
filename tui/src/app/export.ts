import { basename } from "node:path";
import { sanitizeFileName } from "../core/export/name";
import type { NoteIndex } from "../core/knowledge";
import type { App } from "./app";
import type { Command } from "./event";
import { isControlChar } from "./keys";
import { EXPORT_PROMPT, NOTE } from "./screens/ids";
import { viewerOpen } from "./shell/pages";
import * as toast from "./shell/toast";

export const EXPORTED = "note exported as pdf";
export const FAILED = "failed to export pdf";
export const SAVED_HTML_OPENED = "saved as html — print it to pdf from the browser";
export const SAVED_HTML = "saved as html — open it in a browser to print a pdf";

export type Prompt = { noteId: string; path: string; selected: boolean; exists: string | null };

export type ExportRequest = { id: string; title: string; content: string; index: NoteIndex; replace: boolean; path: string };

export type ExportEvent =
  | { t: "pdf"; path: string }
  | { t: "html"; path: string; opened: boolean }
  | { t: "exists"; request: ExportRequest; path: string }
  | { t: "failed"; error: string };

export class ExportState {
  prompt: Prompt | null = null;
  dir = "";
  exporting: string | null = null;
}

function join(dir: string, file: string): string {
  return dir === "" ? file : `${dir.replace(/\/+$/, "")}/${file}`;
}

export function openPrompt(app: App): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const noteId = open.id;
  const file = `${sanitizeFileName(open.title)}.pdf`;
  const commands = app.flushDraft();
  app.export.prompt = { noteId, path: join(app.export.dir, file), selected: true, exists: null };
  app.syncViewport();
  app.setFocus(EXPORT_PROMPT);
  return commands;
}

export function cancel(app: App): Command[] {
  close(app);
  return [];
}

function close(app: App): void {
  if (app.export.prompt === null) {
    return;
  }
  app.export.prompt = null;
  if (app.focus === EXPORT_PROMPT) {
    app.focus = NOTE;
  }
  app.syncViewport();
}

export function confirm(app: App): Command[] {
  const prompt = app.export.prompt;
  if (prompt === null) {
    return [];
  }
  const path = prompt.path.trim();
  if (path === "") {
    return [];
  }
  const commands = app.flushDraft();
  const open = app.note;
  if (open === null || open.id !== prompt.noteId) {
    close(app);
    return commands;
  }
  const request: ExportRequest = { id: open.id, title: open.title, content: open.editor.text(), index: app.index, replace: prompt.exists === path, path };
  const slash = path.lastIndexOf("/");
  if (slash !== -1) {
    const dir = path.slice(0, slash);
    app.export.dir = dir === "" ? "/" : dir;
  }
  app.export.exporting = request.id;
  close(app);
  commands.push({ t: "export", request });
  return commands;
}

export function erase(app: App): Command[] {
  const prompt = app.export.prompt;
  if (prompt !== null) {
    if (prompt.selected) {
      prompt.selected = false;
      prompt.path = "";
    } else {
      prompt.path = [...prompt.path].slice(0, -1).join("");
    }
  }
  return [];
}

export function typeText(app: App, text: string): Command[] {
  const typed = [...text].filter((c) => !isControlChar(c)).join("");
  const prompt = app.export.prompt;
  if (prompt !== null && typed !== "") {
    if (prompt.selected) {
      prompt.selected = false;
      prompt.path = "";
    }
    prompt.path += typed;
  }
  return [];
}

export function onEvent(app: App, event: ExportEvent): Command[] {
  app.export.exporting = null;
  if (event.t === "pdf") {
    toast.success(app, EXPORTED);
  } else if (event.t === "html") {
    toast.info(app, event.opened ? SAVED_HTML_OPENED : SAVED_HTML);
  } else if (event.t === "exists") {
    if (app.note !== null && app.note.id === event.request.id && !viewerOpen(app)) {
      app.export.prompt = { noteId: event.request.id, path: event.request.path, selected: false, exists: event.request.path };
      app.setFocus(EXPORT_PROMPT);
    } else {
      toast.error(app, `${FAILED}: ${basename(event.path)} already exists`);
    }
  } else {
    toast.error(app, `${FAILED}: ${event.error}`);
  }
  app.syncViewport();
  return [];
}

export function afterUpdate(app: App): void {
  const prompt = app.export.prompt;
  if (prompt === null) {
    return;
  }
  const onItsNote = app.note !== null && app.note.id === prompt.noteId;
  if (app.focus !== EXPORT_PROMPT || !onItsNote) {
    const focus = app.focus;
    close(app);
    if (focus !== EXPORT_PROMPT) {
      app.focus = focus;
    }
    app.requestDraw();
  }
}
