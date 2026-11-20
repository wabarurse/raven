import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import type { Rect } from "../../view/buffer";
import { strWidth } from "../../core/text";
import { open as openViewer } from "../attach/viewer";
import { HNOTE } from "../screens/ids";
import { selectedId } from "../screens/list";
import { back as shellBack } from "../shell/pages";
import * as toast from "../shell/toast";
import { quickLook as hnoteQuickLook, retry as flowRetry, shownId } from "./flow";
import { BACK, bodyArea, focusedBlock, shownBlocks } from "./pane";
import type { Zoom } from "./state";

const SCROLL_ROWS = 2;
const KEY_ZOOM = 1.25;
const MIN_ZOOM = 0.2;
const MAX_SCROLL = 32767;

export function scroll(app: App, rows: number): Command[] {
  const pane = app.hnotes.pane;
  if (pane !== null) {
    pane.scroll = Math.min(Math.max(0, pane.scroll + Math.min(Math.max(rows, -32768), MAX_SCROLL)), 65535);
  }
  return [];
}

export const scrollDown = (app: App): Command[] => scroll(app, SCROLL_ROWS);
export const scrollUp = (app: App): Command[] => scroll(app, -SCROLL_ROWS);

export function halfScreen(app: App, down: boolean): Command[] {
  const rows = Math.max(1, Math.floor(bodyArea(app.layout().page).height / 2));
  return scroll(app, down ? rows : -rows);
}

function tops(app: App): number[] {
  const shown = shownBlocks(app);
  return shown === null ? [] : shown[1].map((b) => b.top);
}

function indexAt(list: number[], scrollAt: number): number {
  let at = 0;
  list.forEach((t, i) => {
    if (t <= scrollAt) {
      at = i;
    }
  });
  return at;
}

export function page(app: App, by: number): Command[] {
  const count = app.takeCount() ?? 1;
  const list = tops(app);
  const pane = app.hnotes.pane;
  if (pane === null) {
    return [];
  }
  const to = Math.min(Math.max(indexAt(list, pane.scroll) + by * count, 0), Math.max(0, list.length - 1));
  const top = list[to];
  if (top !== undefined) {
    pane.scroll = top;
  }
  return [];
}

function pageNumber(app: App, number: number): Command[] {
  const list = tops(app);
  const top = list[Math.min(Math.max(0, number - 1), Math.max(0, list.length - 1))];
  if (app.hnotes.pane !== null && top !== undefined) {
    app.hnotes.pane.scroll = top;
  }
  return [];
}

export function go(app: App): Command[] {
  const n = app.takeCount();
  return n === null ? end(app) : pageNumber(app, n);
}

export function home(app: App): Command[] {
  const n = app.takeCount();
  if (n !== null) {
    return pageNumber(app, n);
  }
  if (app.hnotes.pane !== null) {
    app.hnotes.pane.scroll = 0;
  }
  return [];
}

export function end(app: App): Command[] {
  return scroll(app, MAX_SCROLL);
}

function rezoom(app: App, zoom: Zoom): Command[] {
  const before = tops(app);
  const pane = app.hnotes.pane;
  if (pane === null) {
    return [];
  }
  const index = indexAt(before, pane.scroll);
  pane.zoom = zoom;
  const top = tops(app)[index];
  if (top !== undefined) {
    pane.scroll = top;
  }
  return [];
}

export function zoom(app: App, factor: number): Command[] {
  const z = app.hnotes.pane === null ? null : app.hnotes.pane.zoom;
  const now = z !== null && z.t === "scale" ? z.scale : 1;
  const scale = Math.min(Math.max(now * factor, MIN_ZOOM), 1);
  return rezoom(app, scale >= 1 ? { t: "width" } : { t: "scale", scale });
}

export const zoomIn = (app: App): Command[] => zoom(app, KEY_ZOOM);
export const zoomOut = (app: App): Command[] => zoom(app, 1 / KEY_ZOOM);
export const fitPage = (app: App): Command[] => rezoom(app, { t: "page" });
export const fitWidth = (app: App): Command[] => rezoom(app, { t: "width" });

export function retry(app: App): Command[] {
  const id = shownId(app);
  const b = focusedBlock(app);
  return id === null || b === null ? [] : flowRetry(app, id, b.page.id);
}

export function view(app: App): Command[] {
  const b = focusedBlock(app);
  return b !== null && b.state.t === "picture" ? openViewer(app, b.state.src, b.label, "image", null) : [];
}

function focusedSource(app: App): string | null {
  const b = focusedBlock(app);
  return b !== null && b.state.t === "picture" ? b.state.src : null;
}

export function openExternally(app: App): Command[] {
  const src = focusedSource(app);
  return src === null ? [] : [{ t: "files", request: { t: "open", src } }];
}

export function reveal(app: App): Command[] {
  const src = focusedSource(app);
  return src === null ? [] : [{ t: "files", request: { t: "reveal", src } }];
}

export function copyPicture(app: App): Command[] {
  const src = focusedSource(app);
  return src === null ? [] : [{ t: "files", request: { t: "copyImage", src } }];
}

export function quickLook(app: App): Command[] {
  const id = shownId(app);
  return id === null ? [] : hnoteQuickLook(app, id);
}

export function back(app: App): Command[] {
  return app.attach.quickLookOpen ? app.closeQuickLook() : shellBack(app);
}

export function quickLookRow(app: App): Command[] {
  if (app.attach.quickLookOpen) {
    return app.closeQuickLook();
  }
  if (app.list.mode !== "hnotes") {
    toast.info(app, "space shows an hnote's pages in quick look");
    return [];
  }
  const id = selectedId(app);
  return id === null ? [] : hnoteQuickLook(app, id);
}

function inside(r: Rect, x: number, y: number): boolean {
  return x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height;
}

export function mouse(app: App, event: MouseEvent, area: Rect): Command[] {
  const k = event.kind;
  if (k.t === "scrollDown") {
    return event.ctrl ? zoomOut(app) : scroll(app, 3);
  }
  if (k.t === "scrollUp") {
    return event.ctrl ? zoomIn(app) : scroll(app, -3);
  }
  if (!(k.t === "down" && k.button === "left")) {
    return [];
  }
  if (shownId(app) !== null) {
    app.setFocus(HNOTE);
  }
  if (event.row === area.y && event.column <= area.x + 1 + strWidth(BACK)) {
    return back(app);
  }
  const pane = app.hnotes.pane;
  const hit = pane === null ? undefined : pane.hits.find(([r]) => inside(r, event.column, event.row));
  if (hit === undefined || pane === null) {
    return [];
  }
  if (hit[1].t === "tryAgain") {
    pane.nextRefresh = 0;
    return [];
  }
  const id = shownId(app);
  return id === null ? [] : flowRetry(app, id, hit[1].page);
}
