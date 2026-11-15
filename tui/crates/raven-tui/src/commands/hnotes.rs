//! Commands of the hnote viewer page (phase 9, v2 V3).

use super::CommandSpec;
use crate::hnotes::pane;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "hnote.scroll_down", title: "scroll the pages down", run: pane::scroll_down },
    CommandSpec { id: "hnote.scroll_up", title: "scroll the pages up", run: pane::scroll_up },
    CommandSpec { id: "hnote.next_page", title: "next page", run: |app| pane::page(app, 1) },
    CommandSpec { id: "hnote.previous_page", title: "previous page", run: |app| pane::page(app, -1) },
    CommandSpec { id: "hnote.first_page", title: "first page", run: pane::home },
    CommandSpec { id: "hnote.last_page", title: "last page", run: pane::end },
    CommandSpec { id: "hnote.view", title: "preview the page full-screen (zoom and pan)", run: pane::view },
    CommandSpec { id: "hnote.open", title: "open the page in the system viewer", run: pane::open_externally },
    CommandSpec { id: "hnote.retry", title: "retry the page's preview", run: pane::retry },
];
