import { attachmentPosition, embedKind, embedName as coreEmbedName, embedsIn, pagePosition, type Position } from "../../core/attachments";
import type { App } from "../app";
import type { Command, SyncEvent } from "../event";
import { ATTACH_DIALOG } from "../screens/ids";
import { areas, chrome } from "../screens/noteLayout";
import { viewerOpen } from "../shell/pages";
import * as toast from "../shell/toast";
import { fileLinks } from "./caret";
import * as dialog from "./dialog";
import type { FilesEvent } from "./files";
import { fileOf, keyId as keyOf, sourceKey } from "./graphics";
import { insert } from "./insert";
import { CACHE_KEY, cached, defaultProbe, withCached, type ImagesMode, type Probe } from "./probe";
import { closeQuickLook, quickLook } from "./quick";
import { kindOf, PICTURES_KEPT } from "./state";
import * as viewer from "./viewer";

export const IMPORT_FAILED = "could not import: ";
export const IMPORT_RETRY = ". use attach files to retry.";
export const RENAME_FAILED = "could not rename attachment.";
export const IMAGE_COPIED = "image copied";
export const NO_EMBED = "put the caret on an attachment first";

export type Setup = { mode: ImagesMode; probe: Probe | null; terminal: string; cache: unknown; saveDir: string; textSizing: boolean | null };

export function start(app: App, setup: Setup): void {
  const probe: Probe = setup.mode.t === "force" ? { ...defaultProbe(), cell: setup.probe === null ? defaultProbe().cell : setup.probe.cell, graphics: setup.mode.graphics } : (setup.probe ?? defaultProbe());
  const a = app.attach;
  a.mode = setup.mode;
  a.terminal = setup.terminal;
  a.cache = setup.cache;
  a.setGraphics(probe.graphics, probe.cell);
  a.textSizingForced = setup.textSizing;
  a.textSizing = setup.textSizing ?? (setup.probe !== null && setup.probe.textSizing);
  if (setup.saveDir !== "") {
    a.saveDir = setup.saveDir;
  }
}

export function relayout(app: App): void {
  if (app.note !== null) {
    app.note.editor.embedsChanged();
  }
  app.requestDraw();
}

export function afterUpdate(app: App, commands: Command[]): void {
  const a = app.attach;
  if (app.loaded && !a.listed) {
    a.listed = true;
    commands.push({ t: "files", request: { t: "list" } });
  }
  const open = app.note;
  if (open !== null && !open.embeds) {
    open.embeds = true;
    const sizer = a.sizer;
    open.editor.setEmbedRows((line: string, width: number) => sizer.rows(line, width));
  }
  if (app.note !== null) {
    const text = areas(app.layout().note, chrome(app)).text;
    if (text.height > 0 && a.sizer.setTextRows(text.height)) {
      relayout(app);
    }
  }
  if (a.dialog !== null && app.focus !== ATTACH_DIALOG) {
    a.dialog = null;
    app.requestDraw();
  }
  if (a.viewer !== null && !viewerOpen(app)) {
    a.viewer = null;
    app.requestDraw();
  }
  if (app.quitting && a.quickLookOpen) {
    a.quickLookOpen = false;
    const at = commands.findIndex((c) => c.t === "quit");
    commands.splice(at < 0 ? commands.length : at, 0, { t: "files", request: { t: "closeQuickLook" } });
  }
  if (a.pictures.size > PICTURES_KEPT) {
    a.pictures.clear();
    a.askedPictures.clear();
    app.requestDraw();
  }
}

export function onSync(app: App, event: SyncEvent): Command[] {
  if (event.t !== "remoteChanged" && event.t !== "finished") {
    return [];
  }
  app.attach.forgetFailures();
  app.attach.sizer.forgetFailures();
  relayout(app);
  return [{ t: "files", request: { t: "list" } }];
}

export function onEvent(app: App, event: FilesEvent): Command[] {
  const a = app.attach;
  switch (event.t) {
    case "files":
      a.files = event.files;
      break;
    case "attached": {
      let commands: Command[] = [];
      if (event.markdown.length > 0) {
        commands = insert(app, event.note, `\n${event.markdown.join("\n\n")}\n`);
        app.sync.localWrite(app.now);
      }
      if (event.failed.length > 0) {
        toast.error(app, `${IMPORT_FAILED}${event.failed.join(", ")}${IMPORT_RETRY}`);
      }
      return commands;
    }
    case "notFiles":
      return insert(app, event.note, event.text);
    case "renamed":
      if (event.renamed.ok) {
        if (a.dialog !== null && a.dialog.t === "rename") {
          dialog.close(app);
        }
        app.sync.localWrite(app.now);
      } else if (a.dialog !== null && a.dialog.t === "rename") {
        a.dialog.error = event.renamed.error;
      } else {
        toast.error(app, `${RENAME_FAILED} ${event.renamed.error}`);
      }
      break;
    case "deleted":
      if (event.deleted.ok) {
        toast.info(app, `deleted ${event.deleted.data}`);
        app.sync.localWrite(app.now);
      } else {
        toast.error(app, `could not delete the attachment: ${event.deleted.error}`);
      }
      break;
    case "info":
      a.sizer.learn(event.src, event.info);
      a.info.set(event.src, event.info);
      relayout(app);
      viewer.infoArrived(app, event.src);
      break;
    case "picture":
      a.pictures.set(keyOf(event.key), event.picture);
      break;
    case "saved":
      if (event.saved.ok) {
        toast.success(app, `saved to ${event.saved.data}`);
      } else if (event.saved.error.t === "exists") {
        dialog.askReplace(app, event.saved.error.typed);
      } else {
        toast.error(app, `could not save: ${event.saved.error.why}`);
      }
      break;
    case "copiedImage":
      if (event.copied.ok) {
        toast.success(app, IMAGE_COPIED);
      } else {
        toast.error(app, event.copied.error);
      }
      break;
    case "opened":
      if (!event.opened.ok) {
        toast.error(app, event.opened.error);
      }
      break;
    case "quickLook":
      if (event.shown.ok) {
        a.quickLookOpen = event.shown.data;
      } else {
        a.quickLookOpen = false;
        toast.error(app, event.shown.error);
      }
      break;
    case "completed":
      dialog.completed(app, event.typed, event.completed, event.candidates);
      break;
    case "probed": {
      const cache = withCached(a.cache, a.terminal, event.probe);
      a.cache = cache;
      if (a.mode.t === "auto") {
        a.setGraphics(event.probe.graphics, event.probe.cell);
        relayout(app);
      }
      if (a.textSizingForced === null) {
        a.textSizing = event.probe.textSizing;
      }
      app.clearScreen = true;
      app.requestDraw();
      return [{ t: "saveSetting", key: CACHE_KEY, value: cache }];
    }
    case "failed":
      toast.error(app, event.why);
      break;
  }
  return [];
}

export function openLine(app: App, text: string): Command[] | null {
  const embed = embedsIn(text)[0];
  if (embed !== undefined) {
    const src = sourceKey(embed.src);
    const page = app.attach.pdfPages.get(src);
    let position: Position | null = null;
    if (embedKind(embed) === "pdf") {
      position = page === undefined ? attachmentPosition(embed.src) : pagePosition(page);
    }
    const id = fileOf(src);
    const file = id === null ? null : app.attach.file(id);
    const kind = file === null ? embedKind(embed) : kindOf(file);
    const name = file === null ? coreEmbedName(embed) : file.name;
    return viewer.open(app, src, name, kind, position);
  }
  const link = fileLinks(text)[0];
  if (link === undefined) {
    return null;
  }
  const [address, label] = link;
  const src = sourceKey(address);
  const id = fileOf(src);
  const file = id === null ? null : app.attach.file(id);
  return viewer.open(app, src, file === null ? label : file.name, file === null ? "pdf" : kindOf(file), attachmentPosition(address));
}

function lineSource(text: string): string | null {
  const embed = embedsIn(text)[0];
  if (embed !== undefined) {
    return sourceKey(embed.src);
  }
  const link = fileLinks(text)[0];
  return link === undefined ? null : sourceKey(link[0]);
}

export function enterLine(app: App, text: string): Command[] | null {
  const src = lineSource(text);
  if (src === null) {
    return null;
  }
  return app.attach.enterOpensQuickLook() ? quickLook(app, [src]) : openLine(app, text);
}

export function quickLookLine(app: App, text: string): Command[] | null {
  if (app.attach.quickLookOpen) {
    return closeQuickLook(app);
  }
  const src = lineSource(text);
  return src === null ? null : quickLook(app, [src]);
}

export function setCached(app: App): Probe {
  return cached(app.attach.cache, app.attach.terminal) ?? defaultProbe();
}
