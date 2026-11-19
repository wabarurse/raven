import { attachmentMarkdown, stableFileUrl } from "../../core/attachments";
import type { App } from "../app";
import type { Command } from "../event";
import * as toast from "../shell/toast";

export const READING = "leave reading view to change the note";
export const CLOSED = "the note was closed: reuse the attachment from the note menu";

export function base(app: App): string {
  return app.sync.server;
}

export function editable(app: App): string | null {
  const open = app.note;
  if (open === null) {
    return null;
  }
  if (open.editor.mode() === "reading") {
    toast.info(app, READING);
    return null;
  }
  return open.id;
}

export function insert(app: App, note: string, text: string): Command[] {
  if (app.note === null || app.note.id !== note) {
    toast.info(app, CLOSED);
    return [];
  }
  return app.edit({ t: "paste", text });
}

export function insertFile(app: App, note: string, id: string): Command[] {
  const file = app.attach.file(id);
  if (file === null) {
    return [];
  }
  const markdown = attachmentMarkdown(file.name, stableFileUrl(base(app), file.id), file.mimeType);
  return insert(app, note, `\n${markdown}\n`);
}
