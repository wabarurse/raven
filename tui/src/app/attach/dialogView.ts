import { strWidth } from "../../core/text";
import { addMod, BOLD, bg, fg, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { borderedBlock, clear, fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { accept, cancel, field, hint, list, message, selected, step, title } from "./dialog";
import type { Dialog } from "./state";

const LIST_ROWS = 8;
const WIDTH = 64;

type Geometry = { frame: Rect; list: Rect; offset: number };

function geometry(app: App, d: Dialog, screen: Rect): Geometry | null {
  if (d.t === "find" || screen.width < 12 || screen.height < 5) {
    return null;
  }
  const rows = Math.min(list(app, d).length, LIST_ROWS);
  const f = field(d) === null ? 0 : 1;
  const extra = message(app, d) === null ? 0 : 1;
  const height = Math.min(2 + f + extra + rows + 1, screen.height);
  const width = Math.max(Math.min(WIDTH, Math.max(0, screen.width - 4)), Math.min(12, screen.width));
  const frame: Rect = { x: screen.x + Math.floor((screen.width - width) / 2), y: screen.y + Math.floor((screen.height - height) / 3), width, height };
  const sel = selected(d);
  const offset = sel === null ? 0 : Math.max(0, sel - Math.max(0, rows - 1));
  const listArea: Rect = { x: frame.x + 1, y: frame.y + 1 + f + extra, width: width - 2, height: Math.min(rows, Math.max(0, height - (3 + f + extra))) };
  return { frame, list: listArea, offset };
}

function contains(r: Rect, x: number, y: number): boolean {
  return x >= r.x && x < r.x + r.width && y >= r.y && y < r.y + r.height;
}

export function render(app: App, frame: Frame, screen: Rect): void {
  const d = app.attach.dialog;
  if (d === null) {
    return;
  }
  const g = geometry(app, d, screen);
  if (g === null) {
    return;
  }
  const area = g.frame;
  const theme = app.theme;
  const panel = style({ fg: theme.text, bg: theme.panel });
  const quiet = fg(panel, theme.muted);
  const buffer = frame.buffer;
  clear(buffer, area);
  borderedBlock(buffer, area, panel, fg(quiet, theme.border), ` ${fit(title(d), Math.max(0, area.width - 4))} `);
  const inner: Rect = { x: area.x + 1, y: area.y + 1, width: area.width - 2, height: area.height - 2 };
  const width = inner.width;
  let y = inner.y;
  const f = field(d);
  if (f !== null) {
    buffer.setStringn(inner.x, y, "> ", width, quiet);
    const room = Math.max(0, width - 3);
    if (f === "" && d.t === "picker") {
      buffer.setStringn(inner.x + 2, y, "search attachments\u2026", room, quiet);
    }
    let chars = [...f];
    while (strWidth(chars.join("")) > room) {
      chars = chars.slice(1);
    }
    const shown = chars.join("");
    buffer.setStringn(inner.x + 2, y, shown, room, panel);
    frame.setCursor(inner.x + 2 + strWidth(shown), y);
    y += 1;
  }
  const msg = message(app, d);
  if (msg !== null) {
    buffer.setStringn(inner.x, y, fit(msg[0], width), width, msg[1] ? fg(panel, theme.danger) : quiet);
  }
  const chosen = selected(d);
  const la = g.list;
  list(app, d)
    .slice(g.offset, g.offset + la.height)
    .forEach(([label, note], i) => {
      const row = g.offset + i;
      const ly = la.y + i;
      const lit = chosen === row;
      const s = lit ? addMod(bg(panel, theme.selection), BOLD) : panel;
      buffer.setStyle({ ...la, y: ly, height: 1 }, s);
      buffer.setStringn(la.x, ly, lit ? "\u25b8 " : "  ", width, s);
      const room = Math.max(0, width - (3 + strWidth(note) + 1));
      buffer.setStringn(la.x + 2, ly, fit(label, room), room, s);
      if (note !== "" && width > strWidth(note) + 4) {
        buffer.setStringn(la.x + la.width - 1 - strWidth(note), ly, note, strWidth(note), lit ? s : quiet);
      }
    });
  const last = area.y + area.height - 2;
  if (last > inner.y || f === null) {
    buffer.setStringn(inner.x, last, fit(hint(d), width), width, quiet);
  }
}

export function mouse(app: App, event: MouseEvent): Command[] | null {
  const d = app.attach.dialog;
  if (d === null) {
    return null;
  }
  const k = event.kind;
  if (k.t === "scrollDown") {
    return step(app, 1);
  }
  if (k.t === "scrollUp") {
    return step(app, -1);
  }
  if (!(k.t === "down" && k.button === "left")) {
    return [];
  }
  const g = geometry(app, d, { x: 0, y: 0, width: app.size[0], height: app.size[1] });
  if (g === null) {
    return [];
  }
  if (!contains(g.frame, event.column, event.row)) {
    return cancel(app);
  }
  if (contains(g.list, event.column, event.row) && selected(d) !== null) {
    if (d.t === "picker" || d.t === "actions") {
      d.selected = g.offset + (event.row - g.list.y);
    }
    return accept(app);
  }
  return [];
}
