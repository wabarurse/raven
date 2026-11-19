import { strWidth } from "../../core/text";
import { addMod, bg, BOLD, bottom, fg, ITALIC, rect, removeMod, right, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { fit } from "../../view/widgets";
import type { App } from "../app";
import { ROWS } from "./complete";

const MIN_WIDTH = 24;
const MAX_WIDTH = 56;

export function render(app: App, frame: Frame, text: Rect, cursor: [number, number]): void {
  const theme = app.theme;
  const popup = app.note === null ? null : app.note.completion;
  if (popup === null) {
    return;
  }
  const rows = Math.min(popup.options.length, ROWS);
  const widest = popup.options.reduce((m, o) => Math.max(m, strWidth(o.label) + (o.detail === null ? 0 : strWidth(o.detail) + 2)), 0);
  const width = Math.min(Math.min(Math.max(widest + 2, MIN_WIDTH), MAX_WIDTH), text.width);
  if (rows === 0 || width < 4) {
    popup.area = rect(0, 0, 0, 0);
    return;
  }
  const typed = strWidth(popup.query) + 2;
  const x = Math.min(Math.max(Math.max(0, cursor[0] - typed), text.x), Math.max(0, right(text) - width));
  const below = Math.max(0, bottom(text) - (cursor[1] + 1));
  const y = below >= rows || Math.max(0, cursor[1] - text.y) < rows ? cursor[1] + 1 : cursor[1] - rows;
  const area = { x, y, width, height: Math.min(rows, Math.max(0, bottom(text) - y)) };
  popup.area = area;
  const base = style({ fg: theme.text, bg: theme.panel });
  const buffer = frame.buffer;
  const shown = popup.options.slice(popup.top, popup.top + area.height);
  shown.forEach((option, i) => {
    const line = popup.top + i;
    const yy = area.y + i;
    const selected = line === popup.selected;
    const s = selected ? addMod(bg(base, theme.selection), BOLD) : base;
    buffer.setStyle({ ...area, y: yy, height: 1 }, s);
    buffer.setStringn(area.x, yy, " ".repeat(width), width, s);
    const inner = width - 2;
    const detail = option.detail ?? "";
    const labelRoom = Math.max(0, inner - (detail === "" ? 0 : strWidth(detail) + 2));
    buffer.setStringn(area.x + 1, yy, fit(option.label, labelRoom), labelRoom, s);
    if (detail !== "" && inner > strWidth(detail) + 2) {
      const at = area.x + 1 + (inner - strWidth(detail));
      const quiet = addMod(removeMod(fg(s, theme.muted), BOLD), ITALIC);
      buffer.setStringn(at, yy, detail, strWidth(detail), quiet);
    }
  });
}
