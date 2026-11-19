import { strWidth } from "../../core/text";
import { addMod, BOLD, bg, fg, style, type Rect, type Style } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { borderedBlock, centeredLine, clear, fit } from "../../view/widgets";
import type { App } from "../app";
import { renderRows } from "./encode";
import { pageSize, strip as stripOf, banded, ZOOM_ONE, STRIP_BAND, type PdfText, type PictureKey } from "./graphics";
import { IMAGES_OFF, LOADING, MAX_ZOOM, MIN_ZOOM, maxScroll, NO_TEXT, pageText, readingText, selection, TEXT_COLUMNS } from "./viewer";
import { wrapped } from "./embed";

export function centred(frame: Frame, area: Rect, lines: string[], s: Style): void {
  const top = area.y + Math.floor(Math.max(0, area.height - lines.length) / 2);
  lines.forEach((text, row) => {
    const y = top + row;
    if (y < area.y + area.height) {
      centeredLine(frame.buffer, { ...area, y, height: 1 }, fit(text, area.width), s);
    }
  });
}

function sourceSize(app: App): [number, number] | null {
  const v = app.attach.viewer;
  if (v === null) {
    return null;
  }
  const info = app.attach.info.get(v.src);
  if (info === undefined || !info.ok) {
    return null;
  }
  const d = info.data;
  if (d.t === "image") {
    return [d.width, d.height];
  }
  return d.t === "pdf" ? pageSize(d.pdf, v.page) : d.thumbnail;
}

export function stripKey(app: App, body: Rect): PictureKey | null {
  const size = sourceSize(app);
  const v = app.attach.viewer;
  if (size === null || v === null || body.width === 0 || body.height === 0) {
    return null;
  }
  const cell = app.attach.cell;
  const whole = stripOf(size, body.width, ZOOM_ONE, cell);
  const pageFit = Math.min((body.height * Math.max(1, cell[1])) / Math.max(1, whole.pixels[1]), 1);
  const wanted = v.fit.t === "width" ? 1 : v.fit.t === "page" ? pageFit : v.fit.zoom;
  v.zoom = Math.min(Math.max(wanted, MIN_ZOOM), MAX_ZOOM);
  const zoomKey = Math.round(v.zoom * ZOOM_ONE);
  const geometry = stripOf(size, body.width, zoomKey, cell);
  v.body = body;
  v.viewRows = body.height;
  v.stripRows = geometry.rows;
  v.scroll = Math.min(v.scroll, maxScroll(v));
  const scroll = v.scroll;
  const band: [number, number] | null = banded(geometry, body.height) ? [Math.max(0, Math.floor(scroll / body.height) - 1) * body.height, body.height * STRIP_BAND] : null;
  return {
    src: v.src,
    cols: body.width,
    rows: 0,
    zoom: zoomKey,
    centre: [v.centreX, 0],
    graphics: app.attach.graphics,
    cell,
    page: v.kind === "pdf" ? v.page : 0,
    tmux: app.attach.tmux,
    band,
  };
}

function strip(app: App, frame: Frame, body: Rect): void {
  const quiet = style({ fg: app.theme.muted, bg: app.theme.bg });
  if (app.attach.graphics === "off") {
    centred(frame, body, [IMAGES_OFF], quiet);
    return;
  }
  const key = stripKey(app, body);
  if (key === null) {
    centred(frame, body, [LOADING], quiet);
    return;
  }
  const scroll = app.attach.viewer === null ? 0 : app.attach.viewer.scroll;
  app.attach.shownPage(key);
  const picture = app.attach.pictureOf(key);
  if (picture === null) {
    centred(frame, body, [LOADING], quiet);
  } else if (!picture.ok) {
    centred(frame, body, [picture.error], quiet);
  } else {
    const p = picture.data;
    const width = Math.min(p.size[0], body.width);
    const height = p.size[1];
    const x = body.x + Math.floor((body.width - width) / 2);
    const y = body.y + Math.floor(Math.max(0, body.height - height) / 2);
    const area: Rect = { x, y, width, height: body.y + body.height - y };
    renderRows(p.rows, area, Math.min(Math.max(scroll - p.firstRow, 0), 65535), frame.buffer);
  }
}

function pdfTextLayer(app: App, frame: Frame, body: Rect, pdf: PdfText): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const v = app.attach.viewer;
  if (v === null) {
    return;
  }
  const text = pageText(pdf, v.page);
  const width = Math.min(Math.max(0, body.width - 4), TEXT_COLUMNS);
  if (width === 0 || body.height === 0) {
    return;
  }
  const x = body.x + Math.floor((body.width - width) / 2);
  const rows = wrapped(text, width);
  const lines = text.split("\n").length;
  v.line = Math.min(v.line, Math.max(0, lines - 1));
  const height = body.height;
  const firstAt = rows.findIndex(([line]) => line === v.line);
  const first = firstAt < 0 ? 0 : firstAt;
  let last = first;
  rows.forEach(([line], i) => {
    if (line === v.line) {
      last = i;
    }
  });
  if (first < v.top) {
    v.top = first;
  } else if (last >= v.top + height) {
    v.top = last + 1 - height;
  }
  v.top = Math.min(v.top, Math.max(0, rows.length - 1));
  v.linesShown = rows.slice(v.top, v.top + height).map(([line]) => line);
  v.body = body;
  v.viewRows = body.height;
  const [from, to] = selection(v);
  const selecting = v.anchor !== null;
  const needle = v.find === null || v.find.query === "" ? null : v.find.query.toLowerCase();
  const buffer = frame.buffer;
  if (text.trim() === "") {
    buffer.setStringn(x, body.y, NO_TEXT, width, fg(base, theme.muted));
    return;
  }
  rows.slice(v.top, v.top + height).forEach(([line, shown], i) => {
    const y = body.y + i;
    const chosen = selecting && line >= from && line <= to;
    const s = chosen ? bg(base, theme.selection) : base;
    if (chosen) {
      buffer.setStyle({ x, y, width, height: 1 }, s);
    }
    if (line === v.line && x >= 2) {
      buffer.setStringn(x - 2, y, "\u25b8", 1, fg(base, theme.accent));
    }
    buffer.setStringn(x, y, shown, width, s);
    if (needle !== null) {
      const lower = shown.toLowerCase();
      let at = 0;
      for (;;) {
        const start = lower.indexOf(needle, at);
        if (start < 0) {
          break;
        }
        const cells = Math.min(strWidth(lower.slice(0, start)), width);
        const length = Math.min(strWidth(needle), width - cells);
        buffer.setStyle({ x: x + cells, y, width: length, height: 1 }, style({ bg: theme.find }));
        at = start + Math.max(1, needle.length);
      }
    }
  });
}

function outlinePanel(app: App, frame: Frame, body: Rect, pdf: PdfText): void {
  const v = app.attach.viewer;
  const chosen = v === null ? null : v.outline;
  if (chosen === null) {
    return;
  }
  const theme = app.theme;
  const buffer = frame.buffer;
  const width = Math.min(44, Math.max(0, body.width - 2));
  const height = Math.min(pdf.outline.length + 2, body.height);
  const area: Rect = { x: body.x + 1, y: body.y, width, height };
  clear(buffer, area);
  const panel = style({ fg: theme.text, bg: theme.panel });
  borderedBlock(buffer, area, panel, fg(panel, theme.border), " outline ");
  const rows = Math.max(0, height - 2);
  const offset = Math.max(0, chosen - Math.max(0, rows - 1));
  pdf.outline.slice(offset, offset + rows).forEach(([title, page, depth], i) => {
    const index = offset + i;
    const y = area.y + 1 + i;
    const s = index === chosen ? addMod(bg(panel, theme.selection), BOLD) : panel;
    const inner = Math.max(0, width - 2);
    buffer.setStyle({ x: area.x + 1, y, width: inner, height: 1 }, s);
    const label = `${"  ".repeat(Math.max(0, depth - 1))}${title}`;
    const number = `p. ${String(page)}`;
    buffer.setStringn(area.x + 1, y, fit(label, Math.max(0, inner - (strWidth(number) + 1))), inner, s);
    if (inner > strWidth(number)) {
      buffer.setStringn(area.x + 1 + inner - strWidth(number), y, number, strWidth(number), s);
    }
  });
}

export { strip, pdfTextLayer, outlinePanel };
