//! Where everything goes for a terminal size (v2 §1): the page on top fills the screen above
//! the status row (with a rule over it when there is room) and the command row. The editor page
//! has a header row of its own (`‹ notes`, the title, sync) until V5 draws its own.

use ratatui::layout::Rect;

use super::{Page, top};
use crate::app::{App, Layout};

/// Rows the editor page's header takes: the back link and the title, then a rule.
pub const EDITOR_HEADER_ROWS: u16 = 2;

pub fn compute(app: &App) -> Layout {
    let (width, height) = app.size;
    // The command row and the status row, and a rule above the status row from 8 rows up.
    let bottom = match height {
        0..=2 => 0,
        3..=7 => 2,
        _ => 3,
    };
    let command_row = (bottom > 0).then(|| Rect::new(0, height - 1, width, 1));
    let status_row = (bottom > 0).then(|| Rect::new(0, height - bottom, width, bottom - 1));
    let page = Rect::new(0, 0, width, height - bottom);
    let page_on_top = top(app);
    let header = (*page_on_top == Page::Editor && page.height > 6 + EDITOR_HEADER_ROWS)
        .then_some(Rect { height: EDITOR_HEADER_ROWS, ..page });
    let note = match header {
        Some(header) => Rect { y: page.y + header.height, height: page.height - header.height, ..page },
        None => page,
    };
    Layout { page, header, note, content: page_on_top.screen(), status_row, command_row }
}
