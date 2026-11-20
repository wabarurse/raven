import { strWidth } from "../core/text";
import { addMod, bg, BOLD, bottom, fg, right, style, type Rect } from "../view/buffer";
import type { Frame } from "../view/frame";
import { borderedBlock, clear, fit } from "../view/widgets";
import type { App } from "./app";
import type { Command } from "./event";
import { SELECTED_MARK } from "./screens/listView";
import { isPublicNote, itemKey, itemLabel, items, menu, run } from "./share";
import { closePopup } from "./shell/update";

const WIDTH = 44;
const HINT = "j/k move · ⏎ choose · p o e · esc close";

export function area(screen: Rect, rows: number): Rect {
  const width = Math.min(WIDTH, screen.width);
  const height = Math.min(rows + 5, screen.height);
  return { x: screen.x + Math.floor((screen.width - width) / 2), y: screen.y + Math.floor(Math.max(0, screen.height - height) / 3), width, height };
}

export function render(app: App, frame: Frame, screen: Rect): void {
  const m = menu(app);
  if (m === null) {
    return;
  }
  const theme = app.theme;
  const isPublic = isPublicNote(app, m.id);
  const list = items(isPublic);
  const a = area(screen, list.length);
  if (a.width < 20 || a.height < 5) {
    return;
  }
  const base = style({ fg: theme.text, bg: theme.panel });
  const muted = fg(base, theme.muted);
  clear(frame.buffer, a);
  const raw = app.notes.find((n) => n.id === m.id)?.title ?? "";
  const title = raw === "" ? "untitled" : raw;
  borderedBlock(frame.buffer, a, base, muted, ` share · ${fit(title, Math.max(0, a.width - 14))} `);
  const width = a.width - 4;
  const buffer = frame.buffer;
  const state = isPublic ? "public · anyone with the link can read it" : "private · only your devices";
  buffer.setString(a.x + 2, a.y + 1, fit(state, width), base);
  list.forEach((item, index) => {
    const y = a.y + 2 + index;
    const selected = index === Math.min(m.selected, list.length - 1);
    const s = selected ? addMod(bg(base, theme.hover), BOLD) : base;
    buffer.setStyle({ x: a.x + 1, y, width: a.width - 2, height: 1 }, s);
    buffer.setString(a.x + 2, y, fit(`${itemKey(item)}  ${itemLabel(item)}`, width), s);
    if (selected) {
      buffer.setString(a.x + 1, y, SELECTED_MARK, fg(s, theme.accent));
    }
  });
  const hint = fit(HINT, width);
  buffer.setString(a.x + 2 + Math.floor((width - Math.min(strWidth(hint), width)) / 2), bottom(a) - 2, hint, muted);
}

export function click(app: App, screen: Rect, column: number, row: number): Command[] {
  const m = menu(app);
  if (m === null) {
    return [];
  }
  const list = items(isPublicNote(app, m.id));
  const a = area(screen, list.length);
  if (column < a.x || column >= right(a) || row < a.y || row >= bottom(a)) {
    closePopup(app);
    return [];
  }
  const index = row - (a.y + 2);
  const item = index >= 0 ? list[index] : undefined;
  return item === undefined ? [] : run(app, m.id, item);
}
