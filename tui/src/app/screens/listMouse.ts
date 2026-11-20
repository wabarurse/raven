import { bottom, right, type Rect } from "../../view/buffer";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { ensureList } from "../hnotes/flow";
import { fold, rowsArea, setMode } from "./list";
import { activate } from "./listActions";
import { header } from "./listView";

const WHEEL_ROWS = 3;
const DOUBLE_CLICK_MS = 400;

export function mouse(app: App, event: MouseEvent, area: Rect): Command[] {
  const list = rowsArea(area);
  const count = app.list.rows.length;
  const k = event.kind;
  if (k.t === "scrollDown") {
    app.list.offset = Math.min(app.list.offset + WHEEL_ROWS, Math.max(0, app.list.lineCount() - list.height));
    return [];
  }
  if (k.t === "scrollUp") {
    app.list.offset = Math.max(0, app.list.offset - WHEEL_ROWS);
    return [];
  }
  if (k.t !== "down" || k.button !== "left") {
    return [];
  }
  if (event.row === area.y) {
    const h = header(app, area, null);
    const label = h.labels.find(([x, width]) => event.column >= x && event.column < x + width);
    if (label !== undefined) {
      const mode = label[2];
      if (mode !== app.list.mode) {
        setMode(app, mode);
        if (mode === "hnotes") {
          return ensureList(app);
        }
      }
      return [];
    }
    if (h.sync !== null && event.column >= h.sync[0] && event.column < h.sync[0] + h.sync[1]) {
      return app.runCommand("sync.now");
    }
    return [];
  }
  const inside = event.column >= list.x && event.column < right(list) && event.row >= list.y && event.row < bottom(list);
  if (!inside) {
    return [];
  }
  const line = app.list.offset + (event.row - list.y);
  const l = app.list.line(line);
  if (l !== null && l.t === "group") {
    let row = -1;
    for (let r = 0; r < app.list.rows.length; r++) {
      if (app.list.lineOf(r) >= line) {
        row = r;
        break;
      }
    }
    if (row === -1) {
      return [];
    }
    app.list.selected = row;
    return fold(app, "toggle");
  }
  if (l === null || l.row >= count) {
    return [];
  }
  const row = l.row;
  const last = app.list.lastClick;
  const double = last !== null && last[1] === row && Math.max(0, app.now - last[0]) <= DOUBLE_CLICK_MS;
  const again = row === app.list.selected;
  app.list.lastClick = [app.now, row];
  app.list.selected = row;
  if (again || double) {
    app.list.lastClick = null;
    return activate(app);
  }
  return [];
}
