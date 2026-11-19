import { attachmentLink, quoteWithLink, stableFileUrl, type Kind, type Position } from "../../core/attachments";
import type { App } from "../app";
import type { Command } from "../event";
import { ATTACH_DIALOG, ATTACH_VIEWER } from "../screens/ids";
import { back, push, viewerOpen } from "../shell/pages";
import * as dialog from "./dialog";
import { pageCount, type PdfText } from "./graphics";
import { closeQuickLook, quickLook } from "./quick";
import * as toast from "../shell/toast";
import { kindOf, type Viewer } from "./state";

export const WHEEL_ZOOM = 1.1051709180756477;
export const KEY_ZOOM = 1.25;
export const MAX_ZOOM = 8.0;
export const MIN_ZOOM = 0.1;
export const LOADING = "loading\u2026";
export const NO_TEXT = "(this page has no text)";
export const NO_OUTLINE = "this pdf has no outline";
export const IMAGES_OFF = "images are off \u00b7 o opens it";
export const VIDEO_CARD = "video \u2014 o opens it in the system player";
export const RETRY_HINT = "r retries";
export const SELECT_FIRST = "select lines first: v";
export const LINE_ROWS = 2;
export const WHEEL_ROWS = 3;
export const TEXT_COLUMNS = 100;

export function selection(v: Viewer): [number, number] {
  const anchor = v.anchor ?? v.line;
  return [Math.min(anchor, v.line), Math.max(anchor, v.line)];
}

export function stripCols(v: Viewer): number {
  return Math.max(1, Math.round(v.body.width * v.zoom));
}

export function pdfOf(app: App): PdfText | null {
  const v = app.attach.viewer;
  if (v === null) {
    return null;
  }
  const info = app.attach.info.get(v.src);
  return info !== undefined && info.ok && info.data.t === "pdf" ? info.data.pdf : null;
}

export function pageText(pdf: PdfText, page: number): string {
  return pdf.pages[Math.max(0, page - 1)] ?? "";
}

export function readingText(app: App): boolean {
  const v = app.attach.viewer;
  if (v === null || v.kind !== "pdf") {
    return false;
  }
  const pdf = pdfOf(app);
  return v.textLayer || app.attach.graphics === "off" || (pdf !== null && pdf.sizes.length === 0);
}

export function open(app: App, src: string, name: string, kind: Kind, position: Position | null): Command[] {
  const current = app.attach.viewer;
  const returnTo = current !== null ? current.returnTo : app.focus === ATTACH_DIALOG ? app.attach.dialogReturn : app.focus;
  app.attach.dialog = null;
  const selected = position !== null && (position.selection !== null || position.text !== null);
  app.attach.viewer = {
    src,
    name,
    kind,
    returnTo,
    fit: kind === "pdf" ? { t: "width" } : { t: "page" },
    zoom: 1,
    centreX: 500,
    scroll: 0,
    page: position === null ? 1 : Math.max(1, position.page),
    textLayer: selected,
    line: 0,
    anchor: null,
    top: 0,
    outline: null,
    find: null,
    pending: position,
    linesShown: [],
    body: { x: 0, y: 0, width: 0, height: 0 },
    stripRows: 0,
    viewRows: 0,
    dragged: null,
  };
  push(app, { t: "viewer" });
  app.focus = ATTACH_VIEWER;
  infoArrived(app, src);
  return [];
}

export function openFile(app: App, id: string): Command[] {
  const file = app.attach.file(id);
  return file === null ? [] : open(app, `file:${id}`, file.name, kindOf(file), null);
}

export function leave(app: App): Command[] {
  if (app.attach.viewer === null) {
    return [];
  }
  const commands = closeQuickLook(app);
  if (viewerOpen(app)) {
    commands.push(...back(app));
  }
  app.attach.viewer = null;
  app.attach.dialog = null;
  return commands;
}

export function close(app: App): Command[] {
  if (app.attach.quickLookOpen) {
    return closeQuickLook(app);
  }
  const pdf = pdfOf(app);
  const pictures = pdf !== null && pdf.sizes.length > 0 && app.attach.graphics !== "off";
  const v = app.attach.viewer;
  if (v === null) {
    return [];
  }
  if (v.outline !== null || v.find !== null || v.anchor !== null) {
    if (v.outline !== null) {
      v.outline = null;
    } else if (v.find !== null) {
      v.find = null;
    } else {
      v.anchor = null;
    }
    return [];
  }
  if (v.textLayer && pictures) {
    v.textLayer = false;
    return [];
  }
  return leave(app);
}

export function lineAt(page: string, at: number): number {
  let seen = 0;
  const lines = page.split("\n");
  for (let index = 0; index < lines.length; index++) {
    seen += (lines[index] ?? "").length + 1;
    if (at < seen) {
      return index;
    }
  }
  return Math.max(0, lines.length - 1);
}

export function selectedText(page: string, first: number, last: number): [string, number, number] {
  const lines = page.split("\n");
  let start = 0;
  for (const line of lines.slice(0, first)) {
    start += line.length + 1;
  }
  const text = lines.slice(first, last + 1).join("\n");
  const from = Math.min(start, page.length);
  return [text, from, from + text.length];
}

export function infoArrived(app: App, src: string): void {
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (pdf === null || v === null || v.src !== src) {
    return;
  }
  v.page = Math.min(Math.max(v.page, 1), pageCount(pdf));
  const position = v.pending;
  if (position === null) {
    return;
  }
  v.pending = null;
  const page = pageText(pdf, v.page);
  let range: [number, number] | null = null;
  if (position.text !== null && position.text !== "") {
    const at = page.indexOf(position.text);
    if (at >= 0) {
      range = [at, at + position.text.length];
    }
  }
  if (range === null && position.selection !== null) {
    const [from, to] = position.selection;
    if (from < to && to <= page.length) {
      range = [from, to];
    }
  }
  if (range !== null) {
    v.anchor = lineAt(page, range[0]);
    v.line = lineAt(page, Math.max(0, range[1] - 1));
  }
}

export function goTo(v: Viewer, page: number): void {
  if (v.page !== page) {
    v.page = page;
    v.line = 0;
    v.anchor = null;
    v.top = 0;
    v.scroll = 0;
  }
}

export function maxScroll(v: Viewer): number {
  return Math.max(0, v.stripRows - v.viewRows);
}
export const SCROLL_END = 65535;

export function step(app: App, dx: number, dy: number): Command[] {
  return scrollBy(app, dx, dy, LINE_ROWS);
}

export function scrollBy(app: App, dx: number, dy: number, rows: number): Command[] {
  const text = readingText(app);
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (v === null) {
    return [];
  }
  if (v.outline !== null && pdf !== null) {
    v.outline = Math.min(Math.max(0, v.outline + dy), Math.max(0, pdf.outline.length - 1));
    return [];
  }
  if (text) {
    if (pdf === null) {
      return [];
    }
    if (dy !== 0) {
      const lines = pageText(pdf, v.page).split("\n").length;
      v.line = Math.min(Math.max(0, v.line + dy), Math.max(0, lines - 1));
    } else if (dx !== 0) {
      return page(app, dx);
    }
    return [];
  }
  if (dx !== 0) {
    const by = Math.trunc((250 * Math.max(1, v.body.width)) / Math.max(1, stripCols(v)));
    v.centreX = Math.min(Math.max(v.centreX + dx * Math.max(1, by), 0), 1000);
  }
  if (dy !== 0) {
    const atEnd = v.scroll >= maxScroll(v);
    const atTop = v.scroll === 0;
    const pages = pdf === null ? 1 : pageCount(pdf);
    if (v.kind === "pdf" && dy > 0 && atEnd && v.page < pages) {
      goTo(v, v.page + 1);
    } else if (v.kind === "pdf" && dy < 0 && atTop && v.page > 1) {
      goTo(v, v.page - 1);
      v.scroll = SCROLL_END;
    } else {
      const moved = Math.min(v.scroll, maxScroll(v)) + dy * rows;
      v.scroll = Math.min(Math.max(moved, 0), maxScroll(v));
    }
  }
  return [];
}

export function halfScreen(app: App, down: boolean): Command[] {
  const v = app.attach.viewer;
  const rows = v === null ? 1 : Math.max(1, Math.floor(v.viewRows / 2));
  if (readingText(app)) {
    return step(app, 0, down ? rows : -rows);
  }
  return scrollBy(app, 0, down ? 1 : -1, rows);
}

export function page(app: App, by: number): Command[] {
  const pdf = pdfOf(app);
  if (pdf === null) {
    return [];
  }
  const count = app.takeCount() ?? 1;
  const v = app.attach.viewer;
  if (v !== null) {
    goTo(v, Math.min(Math.max(v.page + by * count, 1), pageCount(pdf)));
  }
  return [];
}

export function go(app: App): Command[] {
  const count = app.takeCount();
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (v === null) {
    return [];
  }
  if (pdf !== null) {
    const pages = pageCount(pdf);
    goTo(v, count === null ? pages : Math.min(Math.max(count, 1), pages));
  } else {
    v.scroll = SCROLL_END;
  }
  return [];
}

export function first(app: App): Command[] {
  const count = app.takeCount();
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (v === null) {
    return [];
  }
  if (pdf !== null) {
    goTo(v, count === null ? 1 : Math.min(Math.max(count, 1), pageCount(pdf)));
  }
  v.scroll = 0;
  return [];
}

export function zoom(app: App, factor: number): Command[] {
  const v = app.attach.viewer;
  if (v !== null) {
    const old = Math.max(v.zoom, MIN_ZOOM);
    const z = Math.min(Math.max(old * factor, MIN_ZOOM), MAX_ZOOM);
    v.fit = { t: "zoom", zoom: z };
    const middle = v.scroll + v.viewRows / 2;
    v.scroll = Math.min(SCROLL_END, Math.trunc(Math.max(0, (middle * z) / old - v.viewRows / 2)));
    v.zoom = z;
  }
  return [];
}

export function fitPage(app: App): Command[] {
  const v = app.attach.viewer;
  if (v !== null) {
    v.fit = { t: "page" };
    v.scroll = 0;
    v.centreX = 500;
  }
  return [];
}

export function fitWidth(app: App): Command[] {
  const v = app.attach.viewer;
  if (v !== null) {
    v.fit = { t: "width" };
    v.centreX = 500;
  }
  return [];
}

export function select(app: App): Command[] {
  const v = app.attach.viewer;
  if (v !== null && v.kind === "pdf") {
    v.textLayer = true;
    v.anchor = v.anchor !== null ? null : v.line;
  }
  return [];
}

export function toggleText(app: App): Command[] {
  const v = app.attach.viewer;
  if (v !== null && v.kind === "pdf") {
    v.textLayer = !v.textLayer;
    v.anchor = null;
  }
  return [];
}

export function find(app: App): Command[] {
  const v = app.attach.viewer;
  if (v === null || v.kind !== "pdf") {
    return [];
  }
  v.outline = null;
  if (v.find === null) {
    v.find = { query: "", pages: [], at: 0 };
  }
  dialog.open(app, { t: "find", query: v.find.query });
  return [];
}

export function firstMatch(page: string, query: string): number | null {
  const q = query.toLowerCase();
  const at = page.split("\n").findIndex((line) => line.toLowerCase().includes(q));
  return at < 0 ? null : at;
}

export function setQuery(app: App, query: string): void {
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (pdf === null || v === null) {
    return;
  }
  const needle = query.toLowerCase();
  const pages: number[] = [];
  if (needle !== "") {
    for (let p = 1; p <= pdf.pages.length; p++) {
      if (pageText(pdf, p).toLowerCase().includes(needle)) {
        pages.push(p);
      }
    }
  }
  const found = pages.findIndex((p) => p >= v.page);
  const at = found < 0 ? 0 : found;
  const target = pages[at];
  if (target !== undefined) {
    goTo(v, target);
    v.line = firstMatch(pageText(pdf, target), query) ?? 0;
  }
  v.find = { query, pages, at };
}

export function findStep(app: App, forward: boolean): Command[] {
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (pdf === null || v === null || v.find === null || v.find.pages.length === 0) {
    return [];
  }
  const f = v.find;
  const count = f.pages.length;
  f.at = forward ? (f.at + 1) % count : (f.at + count - 1) % count;
  const target = f.pages[f.at] ?? 1;
  goTo(v, target);
  v.line = firstMatch(pageText(pdf, target), f.query) ?? 0;
  return [];
}

export function findNext(app: App): Command[] {
  return findStep(app, true);
}

export function closeFind(app: App): void {
  if (app.attach.viewer !== null) {
    app.attach.viewer.find = null;
  }
}

export function outline(app: App): Command[] {
  const pdf = pdfOf(app);
  if (pdf === null) {
    return [];
  }
  if (pdf.outline.length === 0) {
    toast.info(app, NO_OUTLINE);
    return [];
  }
  const v = app.attach.viewer;
  if (v !== null) {
    if (v.outline !== null) {
      v.outline = null;
    } else {
      let chosen = 0;
      pdf.outline.forEach((entry, i) => {
        if (entry[1] <= v.page) {
          chosen = i;
        }
      });
      v.outline = chosen;
    }
  }
  return [];
}

export function accept(app: App): Command[] {
  const pdf = pdfOf(app);
  const v = app.attach.viewer;
  if (pdf === null || v === null) {
    return [];
  }
  const chosen = v.outline;
  if (chosen === null) {
    return findNext(app);
  }
  v.outline = null;
  const entry = pdf.outline[chosen];
  if (entry !== undefined) {
    goTo(v, Math.min(Math.max(entry[1], 1), pageCount(pdf)));
  }
  return [];
}

function link(app: App, withSelection: boolean): [string, string] | null {
  const v = app.attach.viewer;
  if (v === null || !v.src.startsWith("file:")) {
    return null;
  }
  const address = stableFileUrl(app.sync.server, v.src.slice(5));
  const pdf = pdfOf(app);
  if (pdf === null) {
    return [attachmentLink(address, v.name, null), ""];
  }
  const [from0, to0] = selection(v);
  const [text, from, to] = selectedText(pageText(pdf, v.page), from0, to0);
  const chosen = (withSelection || v.anchor !== null) && text.trim() !== "";
  const position: Position = { page: v.page, selection: chosen ? [from, to] : null, text: chosen ? text : null };
  return [attachmentLink(address, v.name, position), text];
}

export function copyLink(app: App): Command[] {
  const l = link(app, false);
  if (l === null) {
    return [];
  }
  toast.success(app, "link copied");
  return [{ t: "copy", text: l[0] }];
}

export function yank(app: App): Command[] {
  return app.attach.viewer !== null && app.attach.viewer.kind === "image" ? copyImage(app) : copyLink(app);
}

export function copyQuote(app: App): Command[] {
  if (pdfOf(app) === null) {
    return [];
  }
  if (!readingText(app)) {
    toast.info(app, SELECT_FIRST);
    return [];
  }
  const l = link(app, true);
  if (l !== null && l[1].trim() !== "") {
    toast.success(app, "quote copied");
    return [{ t: "copy", text: quoteWithLink(l[1], l[0]) }];
  }
  toast.info(app, "there is no text on this line");
  return [];
}

export function openExternal(app: App): Command[] {
  const v = app.attach.viewer;
  return v === null ? [] : [{ t: "files", request: { t: "open", src: v.src } }];
}

export function reveal(app: App): Command[] {
  const v = app.attach.viewer;
  return v === null ? [] : [{ t: "files", request: { t: "reveal", src: v.src } }];
}

export function quickLookViewer(app: App): Command[] {
  if (app.attach.quickLookOpen) {
    return closeQuickLook(app);
  }
  const v = app.attach.viewer;
  return v === null ? [] : quickLook(app, [v.src]);
}

export function save(app: App): Command[] {
  const v = app.attach.viewer;
  return v === null ? [] : dialog.save(app, v.src, v.name);
}

export const NOT_AN_IMAGE = "only a picture can be copied";

export function copyImage(app: App): Command[] {
  const v = app.attach.viewer;
  if (v === null) {
    return [];
  }
  if (v.kind !== "image") {
    toast.info(app, NOT_AN_IMAGE);
    return [];
  }
  return [{ t: "files", request: { t: "copyImage", src: v.src } }];
}
