import { bottom, fg, rect, right, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { borderedBlock, clear, fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import * as share from "../share";
import * as shareView from "../shareView";
import { area as helpArea, render as renderHelp, scroll as helpScroll } from "./help";
import { closePopup } from "./update";

export function render(app: App, frame: Frame, area: Rect): void {
  const popup = app.shell.popup;
  if (popup === null) {
    return;
  }
  if (popup.t === "help") {
    renderHelp(app, frame, area);
  } else if (popup.t === "share") {
    shareView.render(app, frame, area);
  } else {
    renderPeek(app, frame, area);
  }
}

function renderPeek(app: App, frame: Frame, screen: Rect): void {
  const popup = app.shell.popup;
  if (popup === null || popup.t !== "peek") {
    return;
  }
  const theme = app.theme;
  const area = helpArea(screen);
  if (area.width < 16 || area.height < 4) {
    return;
  }
  const base = style({ fg: theme.text, bg: theme.panel });
  clear(frame.buffer, area);
  const name = popup.title === "" ? "untitled" : popup.title;
  borderedBlock(frame.buffer, area, base, fg(base, theme.muted), ` ${fit(name, area.width - 4)} `);
  const width = area.width - 4;
  const rows = area.height - 2;
  popup.lines.slice(popup.scroll, popup.scroll + rows).forEach((line, row) => {
    frame.buffer.setString(area.x + 2, area.y + 1 + row, fit(line, width), base);
  });
}

function scrollPeek(app: App, by: number): void {
  const rows = Math.max(0, helpArea(rect(0, 0, app.size[0], app.size[1])).height - 2);
  const popup = app.shell.popup;
  if (popup !== null && popup.t === "peek") {
    const last = Math.max(0, popup.lines.length - rows);
    popup.scroll = Math.min(Math.max(popup.scroll + by, 0), last);
  }
}

export function text(app: App, input: string): Command[] {
  const popup = app.shell.popup;
  if (popup === null) {
    return [];
  }
  if (popup.t === "share") {
    return share.typed(app, input);
  }
  if (popup.t === "help") {
    if (input === "?" || input === "q") {
      closePopup(app);
    } else if (input === "j") {
      helpScroll(app, 1);
    } else if (input === "k") {
      helpScroll(app, -1);
    }
    return [];
  }
  if (input === "q" || input === "K") {
    closePopup(app);
  } else if (input === "j") {
    scrollPeek(app, 1);
  } else if (input === "k") {
    scrollPeek(app, -1);
  }
  return [];
}

export function step(app: App, by: number): Command[] {
  const popup = app.shell.popup;
  if (popup === null) {
    return [];
  }
  if (popup.t === "help") {
    helpScroll(app, by);
  } else if (popup.t === "share") {
    share.step(app, by);
  } else {
    scrollPeek(app, by);
  }
  return [];
}

export function accept(app: App): Command[] {
  const popup = app.shell.popup;
  if (popup === null) {
    return [];
  }
  if (popup.t === "share") {
    return share.accept(app);
  }
  closePopup(app);
  return [];
}

export function mouse(app: App, event: MouseEvent): Command[] | null {
  const popup = app.shell.popup;
  if (popup === null) {
    return null;
  }
  const screen = app.layout().page;
  const k = event.kind;
  if (k.t === "down" && k.button === "left") {
    if (popup.t === "share") {
      return shareView.click(app, screen, event.column, event.row);
    }
    const a = helpArea(screen);
    const inside = event.column >= a.x && event.column < right(a) && event.row >= a.y && event.row < bottom(a);
    if (!inside) {
      closePopup(app);
    }
    return [];
  }
  if (k.t === "down") {
    closePopup(app);
    return [];
  }
  if (k.t === "scrollDown") {
    return step(app, 1);
  }
  if (k.t === "scrollUp") {
    return step(app, -1);
  }
  return [];
}
