//! Commands of the list page (v2 §1.2). Motions take the count typed before them
//! (`App::take_count`).

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens::list::{self, Scroll};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "list.down", title: "next row", run: |app| step(app, 1) },
    CommandSpec { id: "list.up", title: "previous row", run: |app| step(app, -1) },
    CommandSpec { id: "list.first", title: "first row (a count: that row)", run: |app| jump(app, false) },
    CommandSpec { id: "list.last", title: "last row (a count: that row)", run: |app| jump(app, true) },
    CommandSpec { id: "list.half_down", title: "half a page down", run: |app| page(app, 1, 2) },
    CommandSpec { id: "list.half_up", title: "half a page up", run: |app| page(app, -1, 2) },
    CommandSpec { id: "list.page_down", title: "a page down", run: |app| page(app, 1, 1) },
    CommandSpec { id: "list.page_up", title: "a page up", run: |app| page(app, -1, 1) },
    CommandSpec {
        id: "list.scroll_center",
        title: "selected row to the middle",
        run: |app| scroll(app, Scroll::Center),
    },
    CommandSpec {
        id: "list.scroll_top",
        title: "selected row to the top",
        run: |app| scroll(app, Scroll::Top),
    },
    CommandSpec {
        id: "list.scroll_bottom",
        title: "selected row to the bottom",
        run: |app| scroll(app, Scroll::Bottom),
    },
    CommandSpec {
        id: "list.open",
        title: "open (trash: restore; a folded group: unfold)",
        run: list::activate,
    },
    CommandSpec {
        id: "list.fold_toggle",
        title: "fold / unfold the date group",
        run: |app| list::fold(app, list::Fold::Toggle),
    },
    CommandSpec {
        id: "list.fold_close",
        title: "fold the date group",
        run: |app| list::fold(app, list::Fold::Close),
    },
    CommandSpec {
        id: "list.fold_open",
        title: "unfold the date group",
        run: |app| list::fold(app, list::Fold::Open),
    },
    CommandSpec {
        id: "list.fold_all",
        title: "fold every date group",
        run: |app| list::fold(app, list::Fold::CloseAll),
    },
    CommandSpec {
        id: "list.unfold_all",
        title: "unfold every date group",
        run: |app| list::fold(app, list::Fold::OpenAll),
    },
    CommandSpec { id: "list.toggle", title: "notes ↔ hnotes", run: list::toggle },
    CommandSpec { id: "list.next_hit", title: "next match", run: |app| hit(app, 1) },
    CommandSpec { id: "list.previous_hit", title: "previous match", run: |app| hit(app, -1) },
    CommandSpec {
        id: "list.trash",
        title: "move to trash (trash: delete forever)",
        run: list::trash_selected,
    },
    CommandSpec { id: "list.undo_trash", title: "restore the last note trashed", run: list::undo_trash },
    CommandSpec { id: "list.copy_link", title: "copy [[title]]", run: list::copy_link },
    CommandSpec { id: "list.quit", title: "quit (trash: back to notes)", run: list::quit },
    CommandSpec {
        id: "list.clear",
        title: "clear the search",
        run: |app| {
            if app.list.backlinks.is_some() && app.list.filter.is_empty() {
                return list::leave_backlinks(app);
            }
            list::set_filter(app, "")
        },
    },
];

fn step(app: &mut App, by: isize) -> Vec<Command> {
    let count = app.take_count().unwrap_or(1) as isize;
    let rows = app.list_len();
    app.list.step(by * count, rows);
    Vec::new()
}

fn jump(app: &mut App, last: bool) -> Vec<Command> {
    let rows = app.list_len();
    match app.take_count() {
        Some(n) => list::go_to(app, n.saturating_sub(1)),
        None if last => app.list.select(rows.saturating_sub(1)),
        None => app.list.select(0),
    }
    Vec::new()
}

/// Ctrl-D / Ctrl-U move half a page (`divisor` 2), Ctrl-F / Ctrl-B a page.
fn page(app: &mut App, direction: isize, divisor: usize) -> Vec<Command> {
    let count = app.take_count().unwrap_or(1) as isize;
    let rows = list::visible_rows(app).max(1);
    let by = (rows / divisor).max(1) as isize;
    let len = app.list_len();
    app.list.step(direction * by * count, len);
    Vec::new()
}

fn scroll(app: &mut App, to: Scroll) -> Vec<Command> {
    let _ = app.take_count();
    let rows = list::visible_rows(app);
    app.list.scroll_to(to, rows);
    Vec::new()
}

/// `n` / `N`: the next / previous row of a filtered list, around the ends.
fn hit(app: &mut App, by: isize) -> Vec<Command> {
    let count = app.take_count().unwrap_or(1) as isize;
    let rows = app.list_len();
    if rows == 0 {
        return Vec::new();
    }
    let at = (app.list.selected as isize + by * count).rem_euclid(rows as isize) as usize;
    app.list.select(at);
    Vec::new()
}
