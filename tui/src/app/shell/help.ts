import { strWidth } from "../../core/text";
import { addMod, BOLD, bottom, fg, rect, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { borderedBlock, clear, fit } from "../../view/widgets";
import type { App } from "../app";
import { lines, pageName } from "./helpLines";

const HINTS = "j/k or ↑↓ to scroll   esc, q or ? to close";
const WIDTH = 76;
const KEYS_WIDTH = 30;

export function area(screen: Rect): Rect {
  const width = Math.max(Math.min(WIDTH, Math.max(0, screen.width - 4)), Math.min(screen.width, 20));
  const height = Math.max(Math.max(0, screen.height - 2), Math.min(screen.height, 5));
  return { x: screen.x + Math.floor((screen.width - width) / 2), y: screen.y + Math.floor((screen.height - height) / 2), width, height };
}

export function scroll(app: App, by: number): void {
  const rows = Math.max(0, area(rect(0, 0, app.size[0], app.size[1])).height - 3);
  const popup = app.shell.popup;
  if (popup === null || popup.t !== "help") {
    return;
  }
  const last = Math.max(0, lines(popup.page).length - rows);
  popup.scroll = Math.min(Math.max(popup.scroll + by, 0), last);
}

export function render(app: App, frame: Frame, screen: Rect): void {
  const popup = app.shell.popup;
  if (popup === null || popup.t !== "help") {
    return;
  }
  const theme = app.theme;
  const a = area(screen);
  if (a.width < 16 || a.height < 4) {
    return;
  }
  const base = style({ fg: theme.text, bg: theme.panel });
  const muted = fg(base, theme.muted);
  clear(frame.buffer, a);
  borderedBlock(frame.buffer, a, base, fg(base, theme.muted), ` keys · ${pageName(popup.page)} `);
  const width = a.width - 4;
  const rows = a.height - 3;
  const buffer = frame.buffer;
  const keysWidth = Math.min(KEYS_WIDTH, Math.floor(width / 2));
  lines(popup.page)
    .slice(popup.scroll, popup.scroll + rows)
    .forEach((line, row) => {
      const y = a.y + 1 + row;
      if (line.t === "heading") {
        buffer.setString(a.x + 2, y, fit(line.title, width), addMod(muted, BOLD));
      } else if (line.t === "keys") {
        buffer.setString(a.x + 2, y, fit(line.keys, keysWidth), fg(base, theme.accent));
        const x = a.x + 2 + Math.max(Math.min(strWidth(line.keys), keysWidth) + 2, keysWidth + 2);
        buffer.setString(x, y, fit(line.does, Math.max(0, width - (keysWidth + 2))), base);
      }
    });
  buffer.setString(a.x + 2, bottom(a) - 2, fit(HINTS, width), muted);
}
