import { glyph } from "../../core/icons";
import { strWidth } from "../../core/text";
import { localDate, parseIso, type Zone } from "../../core/time";
import { fit } from "../../view/widgets";
import { addMod, BOLD, fg, right, style, type Rect, type Style } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import type { App } from "../app";
import type { ListMode } from "./listState";

export const NAME = "raven";
export const SELECTED_MARK = "▌";
export function hnoteMark(): string {
  return glyph("handwritten");
}
export const EMPTY = "no notes yet. press A to write one.";
export const EMPTY_HNOTES = "no handwritten notes yet. they are written on the ipad (ravenink).";
export const EMPTY_TRASH = "nothing in trash.";
export const EMPTY_BOOKMARKS = "bookmark a note to see it here.";
export const LOADING_HNOTES = "loading handwritten notes…";
export const TRY_AGAIN = "press enter to try again";
export const TAGS_COLUMN = 46;
export const TAGS_FROM_WIDTH = 100;

const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
const DAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];
const DAY_MS = 86_400_000;

export function modeLabel(mode: ListMode): string {
  return mode;
}

export function when(iso: string, nowMs: number, zone: Zone): string {
  const at = parseIso(iso, zone);
  if (at === null) {
    return "";
  }
  const local = (ms: number): number => ms + zone(ms);
  const day = (ms: number): number => Math.floor(local(ms) / DAY_MS);
  const daysAgo = day(nowMs) - day(at);
  const date = localDate(zone, at);
  if (daysAgo <= 0) {
    const l = local(at);
    const minutes = Math.floor((l - Math.floor(l / DAY_MS) * DAY_MS) / 60_000);
    return `${String(Math.floor(minutes / 60)).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`;
  }
  if (daysAgo === 1) {
    return "yesterday";
  }
  if (daysAgo < 7) {
    return DAYS[date.weekday] ?? "";
  }
  const month = MONTHS[date.month - 1] ?? "";
  return date.year === localDate(zone, nowMs).year ? `${month} ${date.day}` : `${month} ${date.day} ${date.year}`;
}

type Header = { labels: [number, number, ListMode][]; sync: [number, number] | null };

function countLabel(app: App): string {
  const plural = (n: number, one: string, many: string): string => (n === 1 ? `1 ${one}` : `${n} ${many}`);
  const shown = app.list.rows.length;
  const [total, one, many]: [number, string, string] =
    app.list.mode === "notes" && app.list.bookmarksOnly ? [app.notes.filter((n) => n.isBookmarked).length, "bookmark", "bookmarks"] : app.list.mode === "notes" ? [app.notes.length, "note", "notes"] : app.list.mode === "hnotes" ? [app.hnotes.listed().length, "hnote", "hnotes"] : [app.shell.trash.length, "note in trash", "notes in trash"];
  return app.list.filter.trim() === "" ? plural(total, one, many) : `${shown} of ${plural(total, one, many)}`;
}

export function header(app: App, area: Rect, frame: Frame | null): Header {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const quiet = fg(base, theme.muted);
  const labels: [number, number, ListMode][] = [];
  let x = area.x + 1;
  const draws: [number, string, Style][] = [[x, NAME, addMod(base, BOLD)]];
  x += NAME.length + 3;
  const modes: ListMode[] = ["notes", "hnotes"];
  if (app.list.mode === "trash") {
    modes.push("trash");
  }
  for (const mode of modes) {
    const active = mode === app.list.mode;
    const name = active && app.list.bookmarksOnly ? (mode === "hnotes" ? "hnote bookmarks" : "bookmarks") : mode;
    const text = active ? `[${name}]` : name;
    const width = strWidth(text);
    labels.push([x, width, mode]);
    draws.push([x, text, active ? addMod(fg(base, theme.accent), BOLD) : quiet]);
    x += width + 2;
  }
  const count = countLabel(app);
  const sync = app.sync.enabled ? app.sync.pill(app.now) : null;
  const room = Math.max(0, right(area) - (x + 1));
  let rightText: string;
  if (sync !== null && strWidth(count) + 3 + strWidth(sync) <= room) {
    rightText = `${count} · ${sync}`;
  } else if (sync !== null) {
    rightText = fit(sync, room);
  } else {
    rightText = fit(count, room);
  }
  const rightX = Math.max(0, right(area) - (strWidth(rightText) + 1));
  const syncAt: [number, number] | null =
    sync === null ? null : [Math.max(0, right(area) - (Math.min(strWidth(sync), strWidth(rightText)) + 1)), Math.min(strWidth(sync), strWidth(rightText))];
  if (frame !== null) {
    for (const [dx, text, s] of draws) {
      if (dx < right(area)) {
        frame.buffer.setStringn(dx, area.y, text, right(area) - dx, s);
      }
    }
    const s = app.sync.shown() === "error" ? fg(base, theme.danger) : quiet;
    if (rightX > Math.max(0, x - 1)) {
      frame.buffer.setString(rightX, area.y, rightText, s);
    }
  }
  return { labels, sync: syncAt };
}

export function emptyText(app: App): [string[], Style] {
  const theme = app.theme;
  const base = style({ fg: theme.muted, bg: theme.bg });
  const filter = app.list.filter.trim();
  if (filter !== "") {
    return [[`no matches for “${filter}”`, "esc clears the search"], base];
  }
  if (app.list.bookmarksOnly) {
    return [[EMPTY_BOOKMARKS, "b on a note's row bookmarks it · q goes back"], base];
  }
  if (app.list.mode === "notes") {
    const error = app.shell.loadError;
    if (error !== null && !app.loaded) {
      return [[`could not read the notes: ${error}`, TRY_AGAIN], fg(base, theme.danger)];
    }
    return app.loaded ? [[EMPTY], base] : [[], base];
  }
  if (app.list.mode === "trash") {
    return [[EMPTY_TRASH, "q goes back to the notes"], base];
  }
  const error = app.hnotes.error;
  if (error !== null && !app.hnotes.loaded()) {
    const why = error.tokenRejected ? "api token rejected · check settings (:settings)" : `could not load handwritten notes: ${error.message}`;
    return [[why, TRY_AGAIN], fg(base, theme.danger)];
  }
  return app.hnotes.loaded() ? [[EMPTY_HNOTES], base] : [[LOADING_HNOTES], base];
}

