import { strWidth } from "../../core/text";
import { hnoteIsInfinite, type HnotePage } from "../../net/remote";
import { addMod, BOLD, bg, fg, style, type Rect, type Style } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, fit } from "../../view/widgets";
import { drawPicture } from "../attach/embedPaint";
import type { App } from "../app";
import { HNOTE } from "../screens/ids";
import { pageSource, shownId, title } from "./flow";
import { newPane, type PaneHit, type Zoom } from "./state";

export const SELECT = "select a handwritten note";
export const SELECT_HINT = "handwritten notes are written on your ipad and shown here.";
export const NO_DRAWING = "no drawing yet";
export const NO_DRAWING_HINT = "open this note on your ipad to add a drawing.";
export const LOADING_PAGES = "loading pages\u2026";
export const PAGES_FAILED = "could not load pages.";
export const INFINITE = "infinite canvas";
export const BACK = "\u2039 hnotes";
const LETTER: [number, number] = [612, 792];

type Shown = { t: "noPreview" } | { t: "loading" } | { t: "failed" } | { t: "picture"; src: string; cols: number };

export type PageBlock = { page: HnotePage; label: string; top: number; body: number; state: Shown };

export function isDrawn(app: App): boolean {
  return app.layout().content === HNOTE;
}

function pageLabel(app: App, id: string, page: HnotePage): string {
  const h = app.hnotes.find(id);
  return h !== null && hnoteIsInfinite(h) ? INFINITE : `page ${String(page.position + 1)}`;
}

export function bodyArea(area: Rect): Rect {
  return { ...area, y: area.y + 2, height: Math.max(0, area.height - 2) };
}

export function blocks(app: App, id: string, width: number, height: number): PageBlock[] {
  const pages = app.hnotes.pages.get(id);
  if (pages === undefined || !pages.ok) {
    return [];
  }
  const cell = app.attach.cell;
  const zoom: Zoom = app.hnotes.pane === null ? { t: "width" } : app.hnotes.pane.zoom;
  const full = Math.max(1, width - 2);
  let top = 0;
  const out: PageBlock[] = [];
  for (const page of pages.data) {
    const label = pageLabel(app, id, page);
    const source = pageSource(app, id, page);
    let state: Shown;
    let body: number;
    if (source === null) {
      state = { t: "noPreview" };
      body = 1;
    } else if (source.t === "loading") {
      state = { t: "loading" };
      body = 1;
    } else if (source.t === "failed") {
      state = { t: "failed" };
      body = 2;
    } else {
      const info = app.attach.infoOf(source.path);
      const size: [number, number] | null = info === null ? LETTER : !info.ok ? null : info.data.t === "image" ? [info.data.width, info.data.height] : LETTER;
      if (size === null) {
        state = { t: "picture", src: source.path, cols: full };
        body = 2;
      } else {
        const [w, h] = size;
        const rowsAt = (cols: number): number => Math.min(Math.max(Math.floor((cols * cell[0] * h) / Math.max(1, Math.max(1, w) * Math.max(1, cell[1]))), 1), 2000);
        let cols = full;
        if (zoom.t === "scale") {
          cols = Math.min(Math.max(Math.round(full * zoom.scale), Math.min(4, full)), full);
        } else if (zoom.t === "page") {
          const room = Math.max(1, height - 2) * cell[1];
          cols = Math.min(Math.max(Math.floor((room * w) / (Math.max(1, h) * Math.max(1, cell[0]))), Math.min(4, full)), full);
        }
        state = { t: "picture", src: source.path, cols };
        body = rowsAt(cols);
      }
    }
    out.push({ page, label, top, body, state });
    top = Math.min(top + body + 2, 65535);
  }
  return out;
}

export function shownBlocks(app: App): [string, PageBlock[]] | null {
  const id = shownId(app);
  if (id === null) {
    return null;
  }
  const body = bodyArea(app.layout().page);
  return [id, blocks(app, id, body.width, body.height)];
}

export function focusedBlock(app: App): PageBlock | null {
  const shown = shownBlocks(app);
  if (shown === null) {
    return null;
  }
  const scroll = app.hnotes.pane === null ? 0 : app.hnotes.pane.scroll;
  const list = shown[1];
  for (let i = list.length - 1; i >= 0; i--) {
    const b = list[i];
    if (b !== undefined && b.top <= scroll) {
      return b;
    }
  }
  return list[0] ?? null;
}

export function hints(app: App): string[] {
  return app.attach.quickLookOpen ? ["\u2423 close quick look", "q back"] : ["j/k scroll", "]/[ page", "+/- zoom", "\u2423 ql", "\u23ce view", "o open", "q back"];
}

function centreOf(text: string, within: Rect): number {
  return within.x + Math.floor(Math.max(0, within.width - strWidth(text)) / 2);
}

function failed(frame: Frame, hits: [Rect, PaneHit][], b: PageBlock, body: Rect, at: (r: number) => number | null, base: Style, quiet: Style, hover: number): void {
  const y0 = at(0);
  if (y0 !== null) {
    const text = `${b.label} \u2014 preview could not load`;
    frame.buffer.setString(centreOf(text, body), y0, text, quiet);
  }
  const y1 = at(1);
  if (y1 !== null) {
    const button = `[ retry ${b.label} ]`;
    const x = centreOf(button, body);
    frame.buffer.setString(x, y1, button, bg(base, hover));
    hits.push([{ x, y: y1, width: strWidth(button), height: 1 }, { t: "retry", page: b.page.id }]);
  }
}

export function render(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const quiet = fg(base, theme.muted);
  const buffer = frame.buffer;
  block(buffer, area, base);
  if (area.width < 4 || area.height < 3) {
    return;
  }
  const id = shownId(app);
  if (id === null) {
    const y = area.y + Math.floor(area.height / 3);
    const centre = (t: string): number => area.x + Math.floor(Math.max(0, area.width - strWidth(t)) / 2);
    buffer.setStringn(centre(SELECT), y, SELECT, area.width, addMod(base, BOLD));
    buffer.setStringn(centre(SELECT_HINT), y + 2, SELECT_HINT, area.width, quiet);
    return;
  }
  const focused = app.focus === HNOTE;
  const hits: [Rect, PaneHit][] = [];
  const body = bodyArea(area);
  let right = "";
  const pages = app.hnotes.pages.get(id);
  if (pages === undefined) {
    buffer.setString(body.x + 1, body.y + 1, LOADING_PAGES, quiet);
  } else if (!pages.ok) {
    const why = pages.error.tokenRejected ? "api token rejected \u00b7 check settings" : `${PAGES_FAILED} ${pages.error.message}`;
    buffer.setStringn(body.x + 1, body.y + 1, why, Math.max(0, body.width - 2), fg(base, theme.danger));
    const again = "[ try again ]";
    buffer.setString(body.x + 1, body.y + 3, again, bg(base, theme.hover));
    hits.push([{ x: body.x + 1, y: body.y + 3, width: strWidth(again), height: 1 }, { t: "tryAgain" }]);
  } else if (pages.data.length === 0) {
    const y = body.y + Math.floor(body.height / 3);
    buffer.setString(centreOf(NO_DRAWING, body), y, NO_DRAWING, addMod(base, BOLD));
    buffer.setStringn(centreOf(NO_DRAWING_HINT, body), y + 2, NO_DRAWING_HINT, body.width, quiet);
  } else {
    right = renderPages(app, frame, body, id, pages.data.length, focused, hits, base, quiet);
  }
  const t = title(app, id);
  buffer.setString(area.x + 1, area.y, BACK, fg(base, theme.accent));
  const x = area.x + 3 + strWidth(BACK);
  const room = Math.max(0, area.x + area.width - (x + strWidth(right) + 2));
  buffer.setStringn(x, area.y, fit(t, room), room, addMod(base, BOLD));
  if (area.width > strWidth(right) + 2) {
    buffer.setString(area.x + area.width - 1 - strWidth(right), area.y, right, quiet);
  }
  buffer.setString(area.x, area.y + 1, "\u2500".repeat(area.width), fg(base, theme.border));
  if (app.hnotes.pane !== null) {
    app.hnotes.pane.hits = hits;
  }
}

function renderPages(app: App, frame: Frame, body: Rect, id: string, count: number, focused: boolean, hits: [Rect, PaneHit][], base: Style, quiet: Style): string {
  const theme = app.theme;
  const list = blocks(app, id, body.width, body.height);
  const last = list[list.length - 1];
  const total = last === undefined ? 0 : last.top + last.body + 1;
  if (app.hnotes.pane === null) {
    app.hnotes.pane = newPane(id);
  }
  const pane = app.hnotes.pane;
  pane.scroll = Math.min(pane.scroll, Math.max(0, total - body.height));
  const scroll = pane.scroll;
  let topIndex = 0;
  list.forEach((b, i) => {
    if (b.top <= scroll) {
      topIndex = i;
    }
  });
  const h = app.hnotes.find(id);
  const right = h !== null && hnoteIsInfinite(h) ? INFINITE : `page ${String(topIndex + 1)} / ${String(count)}`;
  list.forEach((b, index) => {
    const first = b.top;
    const end = b.top + b.body + 1;
    if (end <= scroll || first >= scroll + body.height) {
      return;
    }
    const at = (r: number): number | null => {
      const y = first + r - scroll;
      return y >= 0 && y < body.height ? body.y + y : null;
    };
    const caption = focused && index === topIndex ? fg(quiet, theme.accent) : quiet;
    const s = b.state;
    if (s.t === "noPreview" || s.t === "loading") {
      const y = at(0);
      if (y !== null) {
        const text = `${b.label} \u2014 ${s.t === "loading" ? "loading\u2026" : "no preview yet"}`;
        frame.buffer.setString(centreOf(text, body), y, text, quiet);
      }
    } else if (s.t === "failed") {
      failed(frame, hits, b, body, at, base, quiet, theme.hover);
    } else {
      const key = app.attach.key(s.src, s.cols, b.body);
      const picture = app.attach.pictureOf(key);
      const info = app.attach.info.get(s.src);
      if ((picture !== null && !picture.ok) || (info !== undefined && !info.ok)) {
        failed(frame, hits, b, body, at, base, quiet, theme.hover);
      } else {
        const skip = Math.min(Math.max(0, scroll - first), b.body);
        const visible = Math.min(Math.max(0, first + b.body - Math.max(scroll, first)), body.height);
        if (visible > 0) {
          const y = body.y + Math.max(0, first - scroll);
          const x = body.x + Math.floor(Math.max(0, body.width - s.cols) / 2);
          drawPicture(app.attach, key, { x, y, width: s.cols, height: visible }, skip, frame.buffer, quiet);
        }
      }
    }
    const y = at(b.body);
    if (y !== null) {
      frame.buffer.setString(centreOf(b.label, body), y, b.label, caption);
    }
  });
  return right;
}
