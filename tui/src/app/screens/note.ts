import type { Mode } from "../../core/editor/core";
import type { Follow } from "../../core/editor/links";
import type { TableMenu } from "../../core/editor/table";
import { STATE_KEYS } from "../../store/state";
import type { Rect } from "../../view/buffer";
import type { App } from "../app";
import { store, type Command, type MouseEvent } from "../event";
import { openWith } from "../shell/row";
import { drag, paste, press, wheel } from "../vim/pointer";
import { click as completionClick, wheel as completionWheel } from "./complete";
import { NOTE } from "./ids";
import { areas, chrome } from "./noteLayout";
import { gutterX } from "./noteView";
import { modesToSetting } from "./open";
import { click as stripClick } from "./strip";
import { click as titleClick } from "./title";

export function mouse(app: App, event: MouseEvent, area: Rect): Command[] {
  const { title, text, strip } = areas(area, chrome(app));
  const now = app.now;
  const k = event.kind;
  const pressed = k.t === "down" && k.button === "left";
  if (pressed) {
    const hit = completionClick(app, event.column, event.row);
    if (hit !== null) {
      return hit;
    }
  }
  if (k.t === "scrollDown" || k.t === "scrollUp") {
    const hit = completionWheel(app, event.column, event.row, k.t === "scrollDown");
    if (hit !== null) {
      return hit;
    }
  }
  if (pressed && strip !== null && strip.y === event.row) {
    return stripClick(app, event.column, strip);
  }
  if (pressed && title.height > 0 && event.row === title.y && text.y > title.y) {
    return titleClick(app, event.column, title);
  }
  if (text.width === 0 || text.height === 0) {
    return [];
  }
  const x = Math.min(Math.max(0, event.column - text.x), text.width - 1);
  const y = event.row - text.y;
  const inside = y >= 0 && y < text.height;
  if (k.t === "down" && inside) {
    const embed = app.embedPress(k.button, y);
    if (embed !== null) {
      return embed;
    }
  }
  const open = app.note;
  if (open === null) {
    return [];
  }
  if (pressed && inside) {
    const gx = gutterX(area, text);
    if (gx !== null && event.column === gx) {
      const line = open.editor.lineAtRow(y);
      if (line !== null) {
        open.editor.toggleFold(line);
      }
      return [];
    }
    if (event.column >= text.x && open.editor.unfoldAtCell(event.column - text.x, y)) {
      return [];
    }
  }
  const cy = Math.min(Math.max(y, 0), text.height - 1);
  if (pressed) {
    const count = open.clickCount(now, x, cy);
    const extend = event.shift;
    app.setFocus(NOTE);
    const before = app.note === null ? null : app.note.id;
    const commands = app.edit({ t: "click", x, y: cy, count, extend });
    if ((app.note === null ? null : app.note.id) === before) {
      press(app, extend ? 2 : count);
    }
    return commands;
  }
  if (k.t === "down" && k.button === "right") {
    const menu = open.editor.tableMenuAt(x, cy);
    if (menu === null) {
      return [];
    }
    open.tableMenu = menu;
    app.setFocus(NOTE);
    press(app, 1);
    return openWith(app, "command", "table ");
  }
  if (k.t === "drag" && k.button === "left") {
    const commands = app.edit({ t: "drag", x, y });
    drag(app);
    return commands;
  }
  if (k.t === "scrollDown" || k.t === "scrollUp") {
    wheel(app, k.t === "scrollDown");
  }
  return [];
}

export function tableMenu(app: App, menu: TableMenu, item: number): Command[] {
  const now = app.now;
  const open = app.note;
  if (open !== null) {
    open.editor.setCellEditing(true);
    if (open.editor.tableMenuRun(menu, item, now)) {
      open.dirtyAt = now;
    }
    open.editor.setCellEditing(false);
  }
  return [];
}

export function tableMenuAtCursor(app: App): TableMenu | null {
  const open = app.note;
  if (open === null) {
    return null;
  }
  open.editor.setCursorAt(null);
  open.editor.setCellEditing(true);
  const cursor = open.editor.view().cursor;
  const menu = cursor === null ? null : open.editor.tableMenuAt(cursor[0], cursor[1]);
  open.editor.setCellEditing(false);
  return menu;
}

export function indexChanged(app: App): void {
  if (app.note !== null) {
    app.note.editor.setIndex(app.index, app.note.id);
  }
}

export function follow(app: App, f: Follow): Command[] {
  switch (f.t) {
    case "note": {
      const commands = app.openNote(f.id);
      const open = app.note;
      if (open !== null && open.id === f.id && f.offset !== null) {
        open.editor.jump(byteToChar(open.editor.text(), f.offset));
      }
      return commands;
    }
    case "create": {
      const commands = app.flushDraft();
      commands.push(store({ t: "createTitled", title: f.title }));
      return commands;
    }
    case "external":
      return [{ t: "openUrl", url: f.url }];
    case "error":
      app.notice = f.message;
      return [];
    case "nothing":
      return [];
  }
}

function byteToChar(text: string, offset: number): number {
  let bytes = 0;
  let index = 0;
  for (const c of text) {
    if (bytes === offset) {
      return index;
    }
    if (bytes > offset) {
      return Number.MAX_SAFE_INTEGER;
    }
    bytes += Buffer.byteLength(c, "utf8");
    index += 1;
  }
  return bytes === offset ? index : Number.MAX_SAFE_INTEGER;
}

export type NoteFold = "here" | "open" | "all" | "openAll";

export function fold(app: App, which: NoteFold): Command[] {
  const open = app.note;
  if (open !== null) {
    const e = open.editor;
    if (which === "here") {
      e.foldAtCaret();
    } else if (which === "open") {
      e.unfoldAtCaret();
    } else if (which === "all") {
      e.foldAll();
    } else {
      e.unfoldAll();
    }
  }
  return [];
}

export function followAtCaret(app: App): Command[] {
  const f = app.note === null ? null : app.note.editor.followAtCaret();
  return f === null ? [] : follow(app, f);
}

export function text(app: App, input: string): Command[] {
  return input === "" ? [] : paste(app, input);
}

export function setMode(app: App, mode: Mode): Command[] {
  const open = app.note;
  if (open === null || open.editor.mode() === mode) {
    return [];
  }
  open.editor.setMode(mode);
  if (mode === "live") {
    app.modes.delete(open.id);
  } else {
    app.modes.set(open.id, mode);
  }
  app.syncViewport();
  return [{ t: "saveSetting", key: STATE_KEYS.NOTES_MODES, value: modesToSetting(app.modes) }];
}
