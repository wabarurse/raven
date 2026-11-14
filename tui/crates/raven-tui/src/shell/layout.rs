//! Where everything goes for a terminal size (S1): the ribbon, the explorer, the tab strip,
//! one or two panes and the status bar.

use ratatui::layout::Rect;
use raven_core::workspace::{self, TabKind};

use super::{EXPLORER_MIN, SPLIT_MAX, SPLIT_MIN};
use crate::app::{App, Layout};
use crate::screens::{self, GRAPH, HNOTE, NOTE, OTHER_PANE};

/// The ribbon's width (S2).
pub const RIBBON_WIDTH: u16 = 3;
/// Below this width the ribbon gives its columns to the note.
const MIN_WIDTH_WITH_RIBBON: u16 = 40;
/// Below this width the explorer gives its columns to the note.
const MIN_WIDTH_WITH_EXPLORER: u16 = 48;
/// The widest the explorer is before the user sets a width.
const EXPLORER_DEFAULT_MAX: u16 = 32;
/// What the note keeps when the explorer is at its widest.
const MIN_NOTE_WIDTH: u16 = 20;
/// Two panes need this much each.
const MIN_PANE_WIDTH: u16 = 20;

pub fn compute(app: &App) -> Layout {
    let (width, height) = app.size;
    let ribbon_width = if width >= MIN_WIDTH_WITH_RIBBON { RIBBON_WIDTH } else { 0 };
    let explorer_width = if app.explorer.hidden || width < MIN_WIDTH_WITH_EXPLORER {
        0
    } else {
        // Until a width is set the ribbon and the explorer together take a quarter of the
        // terminal, as the explorer alone did before there was a ribbon.
        let together = (width / 4).clamp(EXPLORER_MIN + ribbon_width, EXPLORER_DEFAULT_MAX);
        let wanted = app.shell.explorer_width.unwrap_or(together - ribbon_width);
        wanted.min(width.saturating_sub(ribbon_width + MIN_NOTE_WIDTH))
    };
    let left = ribbon_width + explorer_width;
    let right = width - left;
    let status_rows = 1.min(height);
    let tab_rows = u16::from(height >= 6);
    let panes = Rect::new(left, tab_rows, right, height - status_rows - tab_rows);

    let two = app.shell.split.is_some() && right > 2 * MIN_PANE_WIDTH;
    let (mut note, mut other, mut divider, mut split_bar) = (panes, None, None, None);
    if two {
        let percent = app.shell.split_percent.unwrap_or(50).clamp(SPLIT_MIN, SPLIT_MAX);
        let room = right - 1;
        let second = ((u32::from(room) * u32::from(percent) / 100) as u16)
            .clamp(MIN_PANE_WIDTH, room - MIN_PANE_WIDTH);
        let main = Rect { width: room - second, ..panes };
        let bar_rows = u16::from(panes.height >= 4);
        let x = main.right() + 1;
        divider = Some(Rect { x: main.right(), width: 1, ..panes });
        split_bar = (bar_rows > 0).then_some(Rect { x, width: second, height: 1, ..panes });
        let pane = Rect { x, y: panes.y + bar_rows, width: second, height: panes.height - bar_rows };
        (note, other) = if app.shell.in_split { (pane, Some(main)) } else { (main, Some(pane)) };
    }
    // A tab that is not a note (the graph) has its own screen in the main pane.
    let kind = app.shell.workspace.active.as_deref().filter(|id| !id.is_empty()).map(workspace::tab_kind);
    // A handwritten tab, or the handwritten view with nothing open (phase 9).
    let hnote = !app.shell.in_split && kind != Some(TabKind::Graph) && crate::hnotes::pane::wanted(app);
    // The graph tab (phase 7) fills the main pane, whichever pane has the keyboard.
    let graph = kind == Some(TabKind::Graph);
    let header_rows = screens::explorer::HEADER_ROWS;
    let footer_rows = screens::footer::rows(app, explorer_width).min(height.saturating_sub(header_rows));
    // The "attachments" section (phase 8) sits on the footer and takes its rows from the list.
    let shelf_rows = if explorer_width > 0 {
        let explorer = Rect::new(ribbon_width, 0, explorer_width, height);
        let foot = Rect { y: height - footer_rows, height: footer_rows, ..explorer };
        crate::attach::catalog::area(app, explorer, foot, header_rows).height
    } else {
        0
    };
    let layout = Layout {
        explorer: (explorer_width > 0).then(|| Rect::new(ribbon_width, 0, explorer_width, height)),
        note,
        status_bar: Rect::new(left, height - status_rows, right, status_rows),
        explorer_footer: footer_rows + shelf_rows,
        ribbon: (ribbon_width > 0).then(|| Rect::new(0, 0, ribbon_width, height)),
        tabs: (tab_rows > 0).then(|| Rect::new(left, 0, right, 1)),
        other,
        split_bar,
        divider,
        content: if graph && !app.shell.in_split {
            GRAPH
        } else if hnote {
            HNOTE
        } else {
            NOTE
        },
        other_content: if graph && app.shell.in_split { GRAPH } else { OTHER_PANE },
    };
    // mockup-pick (throwaway): the gallery may hide or move the chrome.
    crate::mockup::hooks::layout(app, layout)
}
