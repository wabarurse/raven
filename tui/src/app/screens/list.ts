import type { Note } from "../../core/knowledge";
import { hnoteLabel, type Hnote } from "../../net/remote";
import { STATE_KEYS } from "../../store/state";
import type { App } from "../app";
import type { Command } from "../event";
import { ensureList } from "../hnotes/flow";
import { wall } from "../shell/state";
import { groupLines, heldOrder, HEADER_ROW, SORTS, type ListMode, type ListSort } from "./listState";

export function noteAt(app: App, row: number): Note | null {
  const at = app.list.rows[row];
  if (at === undefined) {
    return null;
  }
  if (app.list.mode === "notes") {
    return app.notes[at] ?? null;
  }
  if (app.list.mode === "trash") {
    return app.shell.trash[at] ?? null;
  }
  return null;
}

export function hnoteAt(app: App, row: number): Hnote | null {
  if (app.list.mode !== "hnotes") {
    return null;
  }
  const at = app.list.rows[row];
  return at === undefined ? null : (app.hnotes.listed()[at] ?? null);
}

export function selectedId(app: App): string | null {
  return idAt(app, app.list.selected);
}

function idAt(app: App, row: number): string | null {
  if (app.list.mode === "hnotes") {
    const h = hnoteAt(app, row);
    return h === null ? null : h.id;
  }
  const n = noteAt(app, row);
  return n === null ? null : n.id;
}

function searchHits(app: App): Map<string, number> | null {
  if (app.list.filter.trim() === "" || app.list.mode !== "notes") {
    return null;
  }
  const answer = app.search.answer();
  if (answer === null) {
    return null;
  }
  return new Map(answer.found.map((hit, rank): [string, number] => [answer.index.note(hit.position).id, rank]));
}

type Item = [number, string, string, string];

function items(app: App): Item[] {
  if (app.list.mode === "notes") {
    return app.notes.map((n, at): Item => [at, n.id, app.list.sort === "created" ? n.createdAt : n.updatedAt, n.title]);
  }
  if (app.list.mode === "trash") {
    return app.shell.trash.map((n, at): Item => [at, n.id, n.updatedAt, n.title]);
  }
  return app.hnotes.listed().map((h, at): Item => [at, h.id, app.list.hnoteSort === "created" ? h.createdAt : h.updatedAt, hnoteLabel(h)]);
}

function bookmarkedAt(app: App, at: number): boolean {
  if (app.list.mode === "notes") {
    return app.notes[at]?.isBookmarked === true;
  }
  return app.list.mode === "hnotes" && app.hnotes.listed()[at]?.isPinned === true;
}

export function sortOf(app: App): ListSort | null {
  return app.list.mode === "notes" ? app.list.sort : app.list.mode === "hnotes" ? app.list.hnoteSort : null;
}

function byteCompare(a: string, b: string): number {
  return Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
}

export function rebuild(app: App, keepIn: string | null, reveal: boolean): void {
  const list = app.list;
  const wasEmpty = list.rows.length === 0;
  const keep = keepIn ?? idAt(app, list.selected);
  const filter = list.filter.trim().toLowerCase();
  const hits = searchHits(app);
  const backlinks = list.backlinks;
  const found = items(app)
    .filter(([, id]) => !(backlinks !== null && list.mode === "notes") || backlinks.sources.has(id))
    .filter(([at]) => !list.bookmarksOnly || bookmarkedAt(app, at))
    .filter(([, id, , title]) => filter === "" || (hits !== null ? hits.has(id) : title.toLowerCase().includes(filter)));
  const bookmarked = (at: number): number => (bookmarkedAt(app, at) ? 1 : 0);
  if (hits !== null) {
    found.sort((a, b) => (hits.get(a[1]) ?? 0) - (hits.get(b[1]) ?? 0));
  } else {
    const byTitle = sortOf(app) === "title";
    found.sort((a, b) => bookmarked(b[0]) - bookmarked(a[0]) || (byTitle ? a[3].localeCompare(b[3]) : byteCompare(b[2], a[2])));
  }
  let order = found.map((item) => item[0]);
  if (list.hold && list.mode === "notes" && filter === "") {
    const ids = found.map((item) => item[1]);
    const held = list.held ?? list.rows.map((at) => app.notes[at]?.id).filter((id): id is string => id !== undefined);
    const place = new Map(found.map((item): [string, number] => [item[1], item[0]]));
    order = heldOrder(ids, held)
      .map((id) => place.get(id))
      .filter((at): at is number => at !== undefined);
    list.held = heldOrder(ids, held);
  } else {
    list.held = null;
  }
  if (list.mode === "trash" || hits !== null || sortOf(app) === "title" || list.bookmarksOnly) {
    list.lines = [];
    list.lineOfRow = [];
  } else {
    const times = new Map(found.map((item): [number, string] => [item[0], item[2]]));
    const nowMs = wall(app.shell.clock, app.now);
    const folds = filter === "" ? list.folded : null;
    const [lines, lineOf, rows] = groupLines(order, (at) => times.get(at) ?? "", nowMs, app.shell.clock.zone, folds);
    list.lines = lines;
    list.lineOfRow = lineOf;
    order = rows;
  }
  const idOf = (at: number): string | null => found.find((item) => item[0] === at)?.[1] ?? null;
  if (hits !== null && list.rankedFor !== filter) {
    list.rankedFor = filter;
    list.rows = order;
    list.select(0);
    return;
  }
  if (hits === null) {
    list.rankedFor = null;
  }
  const foundRow = keep === null ? -1 : order.findIndex((at) => idOf(at) === keep);
  list.rows = order;
  if (foundRow !== -1 && (reveal || foundRow !== list.selected)) {
    list.select(foundRow);
  } else if (foundRow === -1 && wasEmpty) {
    list.selected = 0;
  }
  list.selected = Math.min(list.selected, Math.max(0, list.rows.length - 1));
}

export function groupOf(app: App, row: number): string | null {
  const lines = app.list.lines;
  const line = Math.min(app.list.lineOf(row), Math.max(0, lines.length - 1));
  for (let i = line; i >= 0; i--) {
    const l = lines[i];
    if (l !== undefined && l.t === "group") {
      return l.key;
    }
  }
  return null;
}

export function isHeader(app: App, row: number): boolean {
  const at = app.list.rows[row];
  return at !== undefined && at >= HEADER_ROW;
}

export type ListFold = "toggle" | "close" | "open" | "closeAll" | "openAll";

export function fold(app: App, how: ListFold): Command[] {
  const list = app.list;
  if (list.mode === "trash" || list.lines.length === 0) {
    return [];
  }
  const all = list.lines.flatMap((l) => (l.t === "group" ? [l.key] : []));
  const group = groupOf(app, list.selected);
  if (how === "closeAll") {
    all.forEach((k) => list.folded.add(k));
  } else if (how === "openAll") {
    list.folded.clear();
  } else if (group === null) {
    return [];
  } else if (how === "toggle" && list.folded.has(group)) {
    list.folded.delete(group);
  } else if (how === "toggle" || how === "close") {
    list.folded.add(group);
  } else {
    list.folded.delete(group);
  }
  rebuild(app, null, false);
  if (group !== null) {
    for (let row = 0; row < list.rows.length; row++) {
      if (groupOf(app, row) === group) {
        list.select(row);
        break;
      }
    }
  }
  return [{ t: "saveSetting", key: STATE_KEYS.LIST_FOLDS, value: [...list.folded].sort() }];
}

export function restoreFolds(app: App, saved: unknown): void {
  app.list.folded = new Set(Array.isArray(saved) ? saved.filter((k): k is string => typeof k === "string") : []);
  rebuild(app, null, false);
}

export function hold(app: App, on: boolean): void {
  if (app.list.hold === on) {
    return;
  }
  app.list.hold = on;
  if (!on) {
    app.list.held = null;
  }
  rebuild(app, null, false);
}

export function setMode(app: App, mode: ListMode): void {
  const list = app.list;
  if (list.mode === mode) {
    return;
  }
  const id = idAt(app, list.selected);
  if (id !== null) {
    list.remembered.set(list.mode, id);
  }
  list.mode = mode;
  list.bookmarksOnly = false;
  list.backlinks = null;
  list.filter = "";
  list.hold = false;
  list.held = null;
  list.rows = [];
  list.selected = 0;
  list.offset = 0;
  rebuild(app, list.remembered.get(mode) ?? null, true);
}

export function toggle(app: App): Command[] {
  const next: ListMode = app.list.mode === "notes" ? "hnotes" : "notes";
  setMode(app, next);
  return next === "hnotes" ? ensureList(app) : [];
}

export function setFilter(app: App, text: string): Command[] {
  const list = app.list;
  if (list.filter === text) {
    return [];
  }
  list.filter = text;
  list.hold = false;
  list.held = null;
  const commands = list.mode === "notes" && text.trim() !== "" ? app.askSearch(text) : [];
  rebuild(app, null, false);
  list.select(Math.min(list.selected, Math.max(0, list.rows.length - 1)));
  if (text !== "") {
    list.select(0);
  }
  return commands;
}

export function searchAnswered(app: App): boolean {
  if (app.list.mode !== "notes" || app.list.filter.trim() === "") {
    return false;
  }
  rebuild(app, null, false);
  app.list.select(0);
  return true;
}

export function commitFilter(app: App): void {
  app.list.follow = true;
}

export function goTo(app: App, row: number): void {
  app.list.select(Math.min(row, Math.max(0, app.list.rows.length - 1)));
}

export const HEADER_ROWS = 2;

export function rowsArea(area: { x: number; y: number; width: number; height: number }): { x: number; y: number; width: number; height: number } {
  const top = Math.min(HEADER_ROWS, area.height);
  return { ...area, y: area.y + top, height: area.height - top };
}

export function visibleRows(app: App): number {
  const layout = app.layout();
  return layout.content === "list" ? rowsArea(layout.page).height : 0;
}

export function setSort(app: App, sort: ListSort): Command[] {
  const hnotes = app.list.mode === "hnotes";
  if (hnotes) {
    app.list.hnoteSort = sort;
  } else {
    app.list.sort = sort;
  }
  rebuild(app, null, true);
  return [{ t: "saveSetting", key: hnotes ? STATE_KEYS.HNOTES_SORT : STATE_KEYS.NOTES_SORT, value: sort }];
}

export function restoreSort(app: App, saved: unknown, savedHnotes: unknown = null): void {
  app.list.sort = SORTS.find((s) => s === saved) ?? "updated";
  app.list.hnoteSort = SORTS.find((s) => s === savedHnotes) ?? "updated";
  rebuild(app, null, false);
}

export function showBookmarks(app: App, on: boolean): void {
  setMode(app, app.list.mode === "hnotes" ? "hnotes" : "notes");
  app.list.bookmarksOnly = on;
  app.list.filter = "";
  app.list.selected = 0;
  app.list.offset = 0;
  rebuild(app, null, true);
}
