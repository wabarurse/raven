import { embedKind, withEmbedSize } from "../../core/attachments";
import type { Settings } from "../../store/settings";
import type { App } from "../app";
import type { Command } from "../event";
import { NOTE } from "../screens/ids";
import { areas, chrome } from "../screens/noteLayout";
import { viewerOpen } from "../shell/pages";
import * as toast from "../shell/toast";
import { caretLine, charsIn, embedAtCaret } from "./caret";
import * as dialog from "./dialog";
import { resized, shownPage } from "./embed";
import { NO_EMBED, openLine, quickLookLine, relayout, setCached } from "./flow";
import { pageCount, sourceKey } from "./graphics";
import { base, editable } from "./insert";
import { pastedPaths } from "./paths";
import { defaultProbe, MODE_KEY, modeName, modeNamed, nextMode, type ImagesMode } from "./probe";
import { NOT_AN_IMAGE } from "./viewer";

export function applyDisplay(app: App, display: Settings["display"]): void {
  app.attach.enterOnAttachment = display.enterOnAttachment;
  if (app.attach.sizer.setCap(display.inlineMaxRows)) {
    relayout(app);
  }
}

export function setPassthrough(app: App, on: boolean): void {
  if (app.attach.tmux !== on) {
    app.attach.tmux = on;
    app.attach.pictures.clear();
    app.attach.askedPictures.clear();
    app.requestDraw();
  }
}

export function quickLookAtCaret(app: App): Command[] {
  if (app.note === null) {
    return [];
  }
  const [, , text] = caretLine(app.note);
  const commands = quickLookLine(app, text);
  if (commands === null) {
    toast.info(app, NO_EMBED);
    return [];
  }
  return commands;
}

export function attach(app: App): Command[] {
  const note = editable(app);
  if (note !== null) {
    dialog.open(app, { t: "attach", note, path: app.attach.attachDir, hints: [] });
  }
  return [];
}

export function reuse(app: App): Command[] {
  const note = editable(app);
  if (note !== null) {
    dialog.open(app, { t: "picker", note, query: "", selected: 0 });
  }
  return [];
}

export function pasteImage(app: App): Command[] {
  const note = editable(app);
  return note === null ? [] : [{ t: "files", request: { t: "attachClipboard", note, base: base(app) } }];
}

export function paste(app: App, text: string): Command[] | null {
  if (app.focus !== NOTE || viewerOpen(app)) {
    return null;
  }
  const open = app.note;
  if (open === null || open.editor.mode() === "reading") {
    return null;
  }
  const paths = pastedPaths(text);
  return paths === null ? null : [{ t: "files", request: { t: "attach", note: open.id, paths, base: base(app), pasted: text } }];
}

export function openAtCaret(app: App): Command[] {
  if (app.note === null) {
    return [];
  }
  const [, , text] = caretLine(app.note);
  const commands = openLine(app, text);
  if (commands === null) {
    toast.info(app, NO_EMBED);
    return [];
  }
  return commands;
}

export function resize(app: App, wider: boolean): Command[] {
  if (editable(app) === null) {
    return [];
  }
  const columns = areas(app.layout().note, chrome(app)).text.width;
  const cell = Math.max(1, app.attach.cell[0]);
  const at = app.note === null ? null : embedAtCaret(app.note);
  if (at === null) {
    toast.info(app, NO_EMBED);
    return [];
  }
  const size = resized(at.embed, wider, columns * cell, cell);
  if (size === null) {
    return [];
  }
  const old = at.text.slice(at.embed.start, at.embed.end);
  const next = withEmbedSize(old, size[0], size[1]);
  if (next === old) {
    return [];
  }
  const start = at.lineStart + charsIn(at.text.slice(0, at.embed.start));
  const end = start + charsIn(old);
  if (app.note !== null) {
    app.note.editor.setSelection({ anchor: start, head: end });
  }
  const commands = app.edit({ t: "paste", text: next });
  if (app.note !== null) {
    app.note.editor.setSelection({ anchor: start, head: start });
  }
  return commands;
}

export function embedPage(app: App, by: number): Command[] {
  const at = app.note === null ? null : embedAtCaret(app.note);
  if (at === null || embedKind(at.embed) !== "pdf") {
    toast.info(app, NO_EMBED);
    return [];
  }
  const src = sourceKey(at.embed.src);
  const info = app.attach.info.get(src);
  if (info === undefined || !info.ok || info.data.t !== "pdf") {
    return [];
  }
  const pages = pageCount(info.data.pdf);
  const now = shownPage(app.attach, at.embed, src, pages);
  app.attach.pdfPages.set(src, Math.min(Math.max(now + by, 1), pages));
  return [];
}

export function copyEmbed(app: App): Command[] {
  const at = app.note === null ? null : embedAtCaret(app.note);
  if (at === null) {
    toast.info(app, NO_EMBED);
    return [];
  }
  if (embedKind(at.embed) !== "image") {
    toast.info(app, NOT_AN_IMAGE);
    return [];
  }
  return [{ t: "files", request: { t: "copyImage", src: sourceKey(at.embed.src) } }];
}

export function setImages(app: App, mode: ImagesMode): void {
  app.attach.mode = mode;
  const probe = mode.t === "force" ? { ...defaultProbe(), cell: app.attach.cell, graphics: mode.graphics } : setCached(app);
  app.attach.setGraphics(probe.graphics, probe.cell);
  relayout(app);
}

export function cycleImages(app: App): Command[] {
  const mode = nextMode(app.attach.mode);
  setImages(app, mode);
  toast.info(app, `images: ${modeName(mode)}`);
  return [{ t: "saveSetting", key: MODE_KEY, value: modeName(mode) }];
}

export function retry(app: App): Command[] {
  app.attach.forgetFailures();
  app.attach.sizer.forgetFailures();
  relayout(app);
  return [{ t: "sync", request: { t: "run" } }];
}

export function applySettings(app: App, settings: Settings, images: string | null): void {
  const mode = images === null ? null : modeNamed(images);
  if (mode !== null && modeName(mode) !== modeName(app.attach.mode)) {
    setImages(app, mode);
  }
  applyDisplay(app, settings.display);
}
