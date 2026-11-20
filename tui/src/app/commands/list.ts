import type { App } from "../app";
import type { Command } from "../event";
import { fold, goTo, setFilter, toggle, visibleRows } from "../screens/list";
import { activate, copyLink, leaveBacklinks, quit, toggleBookmark, trashSelected, undoTrash } from "../screens/listActions";
import type { Scroll } from "../screens/listState";
import { spec, type CommandSpec } from "./core";

function step(app: App, by: number): Command[] {
  const count = app.takeCount() ?? 1;
  app.list.step(by * count, app.listLen());
  return [];
}

function jump(app: App, last: boolean): Command[] {
  const rows = app.listLen();
  const n = app.takeCount();
  if (n !== null) {
    goTo(app, Math.max(0, n - 1));
  } else {
    app.list.select(last ? Math.max(0, rows - 1) : 0);
  }
  return [];
}

function page(app: App, direction: number, divisor: number): Command[] {
  const count = app.takeCount() ?? 1;
  const rows = Math.max(visibleRows(app), 1);
  const by = Math.max(Math.floor(rows / divisor), 1);
  app.list.step(direction * by * count, app.listLen());
  return [];
}

function scroll(app: App, to: Scroll): Command[] {
  app.takeCount();
  app.list.scrollTo(to, visibleRows(app));
  return [];
}

function hit(app: App, by: number): Command[] {
  const count = app.takeCount() ?? 1;
  const rows = app.listLen();
  if (rows === 0) {
    return [];
  }
  const raw = app.list.selected + by * count;
  app.list.select(((raw % rows) + rows) % rows);
  return [];
}

export const LIST_COMMANDS: readonly CommandSpec[] = [
  spec("list.down", "next row", (app) => step(app, 1)),
  spec("list.up", "previous row", (app) => step(app, -1)),
  spec("list.first", "first row (a count: that row)", (app) => jump(app, false)),
  spec("list.last", "last row (a count: that row)", (app) => jump(app, true)),
  spec("list.half_down", "half a page down", (app) => page(app, 1, 2)),
  spec("list.half_up", "half a page up", (app) => page(app, -1, 2)),
  spec("list.page_down", "a page down", (app) => page(app, 1, 1)),
  spec("list.page_up", "a page up", (app) => page(app, -1, 1)),
  spec("list.scroll_center", "selected row to the middle", (app) => scroll(app, "center")),
  spec("list.scroll_top", "selected row to the top", (app) => scroll(app, "top")),
  spec("list.scroll_bottom", "selected row to the bottom", (app) => scroll(app, "bottom")),
  spec("list.open", "open (trash: restore; a folded group: unfold)", activate),
  spec("list.fold_toggle", "fold / unfold the date group", (app) => fold(app, "toggle")),
  spec("list.fold_close", "fold the date group", (app) => fold(app, "close")),
  spec("list.fold_open", "unfold the date group", (app) => fold(app, "open")),
  spec("list.fold_all", "fold every date group", (app) => fold(app, "closeAll")),
  spec("list.unfold_all", "unfold every date group", (app) => fold(app, "openAll")),
  spec("list.toggle", "notes ↔ hnotes", toggle),
  spec("list.next_hit", "next match", (app) => hit(app, 1)),
  spec("list.previous_hit", "previous match", (app) => hit(app, -1)),
  spec("list.trash", "move to trash (trash: delete forever)", trashSelected),
  spec("list.undo_trash", "restore the last note trashed", undoTrash),
  spec("list.copy_link", "copy [[title]]", copyLink),
  spec("list.bookmark", "bookmark / remove bookmark", toggleBookmark),
  spec("list.quit", "quit (trash: back to notes)", quit),
  spec("list.clear", "clear the search", (app) => (app.list.backlinks !== null && app.list.filter === "" ? leaveBacklinks(app) : setFilter(app, ""))),
];
