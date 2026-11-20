import { bottom, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, clear, fit } from "../../view/widgets";
import type { App } from "../app";
import type { ToastKind } from "./state";

export const TOAST_MS = 4000;
export const ERROR_TOAST_MS = 6000;

export function push(app: App, kind: ToastKind, text: string): void {
  const ms = kind === "error" ? ERROR_TOAST_MS : TOAST_MS;
  app.shell.toasts.push({ kind, text, until: app.now + ms });
  app.requestDraw();
}

export function success(app: App, text: string): void {
  push(app, "success", text);
}

export function error(app: App, text: string): void {
  push(app, "error", text);
}

export function info(app: App, text: string): void {
  push(app, "info", text);
}

export function render(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const toast = app.shell.toasts[app.shell.toasts.length - 1];
  if (toast === undefined || area.width < 4 || area.height === 0) {
    return;
  }
  const row = { ...area, y: bottom(area) - 1, height: 1 };
  const colour = toast.kind === "success" ? theme.accent : toast.kind === "error" ? theme.danger : theme.muted;
  const base = style({ fg: colour, bg: theme.bg });
  clear(frame.buffer, row);
  block(frame.buffer, row, base);
  frame.buffer.setString(row.x + 1, row.y, fit(toast.text, row.width - 2), base);
}
