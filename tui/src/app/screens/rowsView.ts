import { strWidth } from "../../core/text";
import { addMod, BOLD, bottom, fg, right, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { back } from "../shell/pages";
import { rowPrompt } from "../shell/rowState";
import { cmdline } from "../vim/session";
import { BACK, fitted, headerTitle, hints, message, statusLeft, toastColour } from "./rows";

function dropFirst(text: string): string {
  return [...text].slice(1).join("");
}

export function renderStatus(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.muted, bg: theme.bg });
  block(frame.buffer, area, base);
  const buffer = frame.buffer;
  let row = area;
  if (area.height >= 2) {
    buffer.setString(area.x, area.y, "─".repeat(area.width), fg(base, theme.border));
    row = { ...area, y: bottom(area) - 1, height: 1 };
  }
  if (row.width < 4) {
    return;
  }
  const width = row.width - 2;
  const left = fit(statusLeft(app), width);
  buffer.setString(row.x + 1, row.y, left, addMod(fg(base, theme.text), BOLD));
  const room = Math.max(0, width - (strWidth(left) + 4));
  const rightText = fitted(hints(app), room);
  if (rightText !== "") {
    buffer.setString(right(row) - 1 - strWidth(rightText), row.y, rightText, base);
  }
}

export function renderCommand(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  block(frame.buffer, area, base);
  if (area.width < 4) {
    return;
  }
  const width = area.width - 2;
  const line = cmdline(app);
  if (line !== null) {
    const [kind, typed] = line;
    const at = app.vim.engine.cmdlineCursor() ?? Number.MAX_SAFE_INTEGER;
    const before = [...typed].slice(0, at).join("");
    let text = `${kind}${typed}`;
    let head = `${kind}${before}`;
    while (strWidth(head) > Math.max(0, width - 1) && [...head].length > 1) {
      head = dropFirst(head);
      text = dropFirst(text);
    }
    frame.buffer.setStringn(area.x + 1, area.y, text, width, base);
    frame.setCursor(Math.min(area.x + 1 + strWidth(head), right(area) - 1), area.y);
    return;
  }
  const input = app.shell.row.input;
  if (input !== null) {
    let text = `${rowPrompt(input.kind)}${input.text}`;
    while (strWidth(text) > Math.max(0, width - 1) && [...text].length > 1) {
      text = dropFirst(text);
    }
    frame.buffer.setString(area.x + 1, area.y, text, base);
    frame.setCursor(Math.min(area.x + 1 + strWidth(text), right(area) - 1), area.y);
    return;
  }
  const m = message(app);
  if (m !== null) {
    const [text, kind] = m;
    const s = app.shell.confirm !== null ? fg(base, theme.accent) : fg(base, toastColour(theme, kind));
    frame.buffer.setString(area.x + 1, area.y, fit(text, width), s);
  }
}

export function renderHeader(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const quiet = fg(base, theme.muted);
  block(frame.buffer, area, base);
  if (area.width < 12 || area.height === 0) {
    return;
  }
  const buffer = frame.buffer;
  buffer.setString(area.x + 1, area.y, BACK, fg(base, theme.accent));
  const titleX = area.x + 1 + strWidth(BACK) + 2;
  const sync = fit(app.sync.enabled ? app.sync.pill(app.now) : "", Math.ceil((area.width * 7) / 20));
  if (sync !== "") {
    const s = app.sync.shown() === "error" ? fg(base, theme.danger) : quiet;
    buffer.setString(right(area) - 1 - strWidth(sync), area.y, sync, s);
  }
  const title = headerTitle(app);
  const room = Math.max(0, right(area) - (titleX + strWidth(sync) + 3));
  buffer.setString(titleX, area.y, fit(title, room), addMod(base, BOLD));
  if (area.height >= 2) {
    buffer.setString(area.x, area.y + 1, "─".repeat(area.width), fg(base, theme.border));
  }
}

export function headerMouse(app: App, event: MouseEvent, area: Rect): Command[] {
  if (event.kind.t !== "down" || event.kind.button !== "left" || event.row !== area.y) {
    return [];
  }
  const column = Math.max(0, event.column - area.x);
  if (column >= 1 && column < 1 + strWidth(BACK)) {
    return back(app);
  }
  if (app.sync.enabled && event.column >= Math.max(0, right(area) - Math.floor(area.width / 3))) {
    return app.runCommand("sync.now");
  }
  return [];
}
