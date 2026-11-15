//! Commands of the hnote viewer page (phase 9, v2 V3, V6).

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::hnotes::pane;
use crate::screens::list::{self, ListMode};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "hnote.scroll_down", title: "scroll the pages down", run: pane::scroll_down },
    CommandSpec { id: "hnote.scroll_up", title: "scroll the pages up", run: pane::scroll_up },
    CommandSpec {
        id: "hnote.half_down",
        title: "half a screen down",
        run: |app| pane::half_screen(app, true),
    },
    CommandSpec { id: "hnote.half_up", title: "half a screen up", run: |app| pane::half_screen(app, false) },
    CommandSpec { id: "hnote.next_page", title: "next page", run: |app| pane::page(app, 1) },
    CommandSpec { id: "hnote.previous_page", title: "previous page", run: |app| pane::page(app, -1) },
    CommandSpec { id: "hnote.first_page", title: "first page", run: pane::home },
    CommandSpec { id: "hnote.last_page", title: "last page", run: pane::end },
    CommandSpec { id: "hnote.go", title: "page n (a count before g), or the last page", run: pane::go },
    CommandSpec { id: "hnote.zoom_in", title: "wider pages", run: pane::zoom_in },
    CommandSpec { id: "hnote.zoom_out", title: "narrower pages", run: pane::zoom_out },
    CommandSpec { id: "hnote.fit_page", title: "fit a whole page", run: pane::fit_page },
    CommandSpec { id: "hnote.fit_width", title: "fit the width", run: pane::fit_width },
    CommandSpec { id: "hnote.copy_picture", title: "copy the page's picture", run: pane::copy_picture },
    CommandSpec { id: "hnote.quick_look", title: "quick look of every page", run: pane::quick_look },
    CommandSpec { id: "hnote.view", title: "preview the page full-screen (zoom and pan)", run: pane::view },
    CommandSpec { id: "hnote.open", title: "open the page in the system viewer", run: pane::open_externally },
    CommandSpec { id: "hnote.reveal", title: "show the page's picture in finder", run: pane::reveal },
    CommandSpec { id: "hnote.retry", title: "retry the page's preview", run: pane::retry },
    CommandSpec { id: "hnote.back", title: "back (closes quick look first)", run: pane::back },
    // The list page (v2 §1.2): Space on an hnote's row.
    CommandSpec { id: "hnote.quick_look_row", title: "quick look of the hnote's pages", run: quick_look_row },
];

/// Space on the list: Quick Look of every page of the selected hnote (closes it when open).
fn quick_look_row(app: &mut App) -> Vec<Command> {
    if app.attach.quick_look_open {
        return crate::attach::close_quick_look(app);
    }
    if app.list.mode != ListMode::Hnotes {
        crate::shell::toast::info(app, "space shows an hnote's pages in quick look");
        return Vec::new();
    }
    match list::selected_id(app) {
        Some(id) => crate::hnotes::quick_look(app, &id),
        None => Vec::new(),
    }
}
