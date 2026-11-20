import { UNAVAILABLE } from "../../core/attachments";
import { strWidth } from "../../core/text";
import { addMod, BOLD, bg, fg, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { title as hnoteTitle } from "../hnotes/flow";
import { pageName } from "../shell/state";
import { mouse as dialogMouse } from "./dialogView";
import { pageCount } from "./graphics";
import * as v from "./viewer";
import { centred, outlinePanel, pdfTextLayer, strip } from "./viewerView";

function headerRight(app: App): string {
  const viewer = app.attach.viewer;
  if (viewer === null) {
    return "";
  }
  const f = viewer.fit;
  const zoom = f.t === "page" ? "fit" : f.t === "width" ? "fit width" : `${String(Math.round(f.zoom * 100))}%`;
  const info = app.attach.info.get(viewer.src);
  if (info === undefined || !info.ok) {
    return "";
  }
  const d = info.data;
  if (d.t === "pdf") {
    let out = `page ${String(viewer.page)} / ${String(pageCount(d.pdf))}`;
    if (viewer.anchor !== null) {
      const [from, to] = v.selection(viewer);
      const count = to + 1 - from;
      out += ` \u00b7 ${String(count)} line${count === 1 ? "" : "s"} selected`;
    } else if (v.readingText(app)) {
      out += " \u00b7 text";
    } else {
      out += ` \u00b7 ${zoom}`;
    }
    return out;
  }
  if (d.t === "image") {
    return `${String(d.width)}\u00d7${String(d.height)} \u00b7 ${zoom}`;
  }
  return "video";
}

function backName(app: App): string {
  const stack = app.shell.stack;
  const page = stack.length >= 2 ? stack[stack.length - 2] : undefined;
  if (page === undefined) {
    return "notes";
  }
  if (page.t === "editor") {
    return app.note === null ? "editor" : app.note.title;
  }
  if (page.t === "hnote") {
    return hnoteTitle(app, page.id);
  }
  return pageName(page);
}

export function hints(app: App): string[] {
  const viewer = app.attach.viewer;
  if (viewer === null) {
    return ["q back"];
  }
  if (app.attach.quickLookOpen) {
    return ["\u2423 close quick look", "q back"];
  }
  if (viewer.kind === "pdf" && viewer.anchor !== null) {
    return ["j/k extend", "y copy link", "Y copy quote", "Esc cancel"];
  }
  if (viewer.kind === "pdf" && v.readingText(app)) {
    return ["j/k line", "]/[ page", "v select", "Y quote", "/ find", "T page", "q back"];
  }
  if (viewer.kind === "pdf") {
    return ["j/k scroll", "]/[ page", "12G page 12", "+/- zoom", "0 fit", "/ find", "\u2423 quick look", "o preview", "q back"];
  }
  if (viewer.kind === "image") {
    return ["+/- zoom", "hjkl pan", "\u2423 quick look", "o open", "q back"];
  }
  return ["o open", "\u2423 quick look", "q back"];
}

export function render(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const quiet = fg(base, theme.muted);
  block(frame.buffer, area, base);
  const viewer = app.attach.viewer;
  if (viewer === null || area.height < 4 || area.width < 8) {
    return;
  }
  const { src, name, page } = viewer;
  const back = `\u2039 ${backName(app)}`;
  const info = app.attach.infoOf(src);
  const head: Rect = { ...area, height: 1 };
  const rule: Rect = { ...area, y: area.y + 1, height: 1 };
  const body: Rect = { ...area, y: area.y + 2, height: area.height - 2 };
  const finding = app.attach.dialog !== null && app.attach.dialog.t === "find";
  let findRow: Rect | null = null;
  if (finding && body.height > 2) {
    body.height -= 1;
    findRow = { ...area, y: body.y + body.height, height: 1 };
  }
  if (info === null) {
    centred(frame, body, [v.LOADING], quiet);
  } else if (!info.ok) {
    centred(frame, body, [info.error, info.error === UNAVAILABLE ? v.RETRY_HINT : ""], quiet);
  } else if (info.data.t === "image") {
    strip(app, frame, body);
  } else if (info.data.t === "video") {
    if (info.data.thumbnail !== null && body.height > 3) {
      strip(app, frame, { ...body, height: body.height - 2 });
      centred(frame, { ...body, y: body.y + body.height - 1, height: 1 }, [v.VIDEO_CARD], quiet);
    } else {
      centred(frame, body, [v.VIDEO_CARD], quiet);
    }
  } else {
    if (v.readingText(app)) {
      pdfTextLayer(app, frame, body, info.data.pdf);
    } else {
      strip(app, frame, body);
    }
    outlinePanel(app, frame, body, info.data.pdf);
  }
  const right = headerRight(app);
  const buffer = frame.buffer;
  buffer.setStyle(head, base);
  buffer.setString(head.x + 1, head.y, back, fg(base, theme.accent));
  const x = head.x + 3 + strWidth(back);
  const room = Math.max(0, head.x + head.width - (x + strWidth(right) + 2));
  buffer.setStringn(x, head.y, fit(name, room), room, addMod(base, BOLD));
  if (head.width > strWidth(right) + 2) {
    buffer.setString(head.x + head.width - 1 - strWidth(right), head.y, right, quiet);
  }
  buffer.setString(rule.x, rule.y, "\u2500".repeat(rule.width), fg(base, theme.border));
  const find = app.attach.viewer === null ? null : app.attach.viewer.find;
  const d = app.attach.dialog;
  if (findRow !== null && d !== null && d.t === "find") {
    const row = findRow;
    const width = row.width - 2;
    const label = "search pdf: ";
    let count = "";
    if (find !== null && find.pages.length > 0) {
      count = `${String(find.at + 1)} of ${String(find.pages.length)} pages`;
    } else if (find !== null && find.query !== "") {
      count = "no matches";
    }
    const field = bg(base, theme.panel);
    buffer.setStyle(row, field);
    buffer.setStringn(row.x + 1, row.y, label, width, fg(field, theme.muted));
    const fx = row.x + 1 + strWidth(label);
    const fieldRoom = Math.max(0, width - (strWidth(label) + strWidth(count) + 2));
    buffer.setStringn(fx, row.y, fit(d.query, fieldRoom), fieldRoom, field);
    if (width > strWidth(count)) {
      buffer.setString(row.x + row.width - 1 - strWidth(count), row.y, count, fg(field, theme.muted));
    }
    frame.setCursor(fx + Math.min(strWidth(d.query), fieldRoom), row.y);
  } else if (find !== null && !v.readingText(app) && info !== null && info.ok && info.data.t === "pdf" && find.query !== "" && body.height > 1) {
    const text = v.pageText(info.data.pdf, page);
    const line = v.firstMatch(text, find.query);
    if (line !== null) {
      const hit = (text.split("\n")[line] ?? "").trim();
      const shown = ` p. ${String(page)}: ${hit} \u00b7 n next \u00b7 N previous `;
      const row: Rect = { ...body, y: body.y + body.height - 1, height: 1 };
      const lit = bg(base, theme.find);
      buffer.setStyle(row, lit);
      buffer.setStringn(row.x, row.y, fit(shown, row.width), row.width, lit);
    }
  }
}

export function mouse(app: App, event: MouseEvent): Command[] {
  const fromDialog = dialogMouse(app, event);
  if (fromDialog !== null) {
    return fromDialog;
  }
  const text = v.readingText(app);
  const viewer = app.attach.viewer;
  if (viewer === null) {
    return [];
  }
  const lineUnder = (): number | null => {
    const row = event.row - viewer.body.y;
    if (row < 0 || event.row >= viewer.body.y + viewer.body.height) {
      return null;
    }
    return viewer.linesShown[row] ?? null;
  };
  const k = event.kind;
  if (k.t === "down" && k.button === "left" && event.row === 0 && event.column < 3) {
    return v.leave(app);
  }
  if (k.t === "scrollUp" || k.t === "scrollDown") {
    const up = k.t === "scrollUp";
    if (event.ctrl) {
      return v.zoom(app, up ? v.WHEEL_ZOOM : 1 / v.WHEEL_ZOOM);
    }
    if (text) {
      return v.step(app, 0, up ? -v.WHEEL_ROWS : v.WHEEL_ROWS);
    }
    return v.scrollBy(app, 0, up ? -1 : 1, v.WHEEL_ROWS);
  }
  if (k.t === "down" && k.button === "right" && viewer.kind === "image") {
    return v.copyImage(app);
  }
  if (k.t === "down" && k.button === "left") {
    if (text) {
      const line = lineUnder();
      if (line !== null) {
        viewer.line = line;
        viewer.anchor = null;
      }
    } else {
      viewer.dragged = [event.column, event.row];
    }
    return [];
  }
  if (k.t === "drag" && k.button === "left") {
    if (text) {
      const line = lineUnder();
      if (line !== null) {
        viewer.anchor = viewer.anchor ?? viewer.line;
        viewer.line = line;
      }
      return [];
    }
    const was = viewer.dragged;
    viewer.dragged = [event.column, event.row];
    if (was === null) {
      return [];
    }
    const dy = was[1] - event.row;
    const dx = was[0] - event.column;
    viewer.scroll = Math.min(Math.max(viewer.scroll + dy, 0), v.maxScroll(viewer));
    const per = Math.trunc(1000 / Math.max(1, v.stripCols(viewer)));
    viewer.centreX = Math.min(Math.max(viewer.centreX + dx * per, 0), 1000);
    return [];
  }
  if (k.t === "up") {
    viewer.dragged = null;
  }
  return [];
}
