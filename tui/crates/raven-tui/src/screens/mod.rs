//! The screen registry: the pages of the shell (v2 V3) and the parts drawn around and over them.
//!
//! A screen is a file here with a `SCREEN` entry: how it draws, what the pointer does in it and
//! which key-map context applies while it has the focus. The shell (`app.rs`) only knows the
//! registry — a phase that adds a page or a field adds a file and lists it in [`SCREENS`].

pub mod complete;
pub mod find_bar;
pub mod list;
pub mod note;
pub mod popup;
pub mod rows;
pub mod strip;
pub mod title;

use crossterm::event::MouseEvent;
use ratatui::Frame;
use ratatui::layout::Rect;

use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;

/// A screen's name. Compared by value; focus and layout refer to screens by it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ScreenId(pub &'static str);

/// The list page (v2 §1.2).
pub const LIST: ScreenId = ScreenId("list");
/// The editor page's note.
pub const NOTE: ScreenId = ScreenId("note");
/// The editor page's header row: `‹ notes`, the title, sync.
pub const PAGE_HEADER: ScreenId = ScreenId("page-header");
/// The find bar: drawn by the note pane, a screen of its own for the focus and its keys.
pub const FIND: ScreenId = ScreenId("find");
/// The status row at the bottom of every page.
pub const STATUS_ROW: ScreenId = ScreenId("status-row");
/// The command row under it: `:` and `/`, messages, questions.
pub const COMMAND_ROW: ScreenId = ScreenId("command-row");
/// Whatever popup is open over the page: ⌥Space search, the page's keys.
pub const POPUP: ScreenId = ScreenId("popup");
/// The path prompt of "export pdf…": drawn by the note pane, a screen of its own for the focus
/// and its keys.
pub const EXPORT_PROMPT: ScreenId = ScreenId("export-prompt");
/// The graph page (G17): the canvas, with its header and footer.
pub const GRAPH: ScreenId = ScreenId("graph");
/// The graph's settings pane: drawn by the graph screen, a screen of its own for the focus.
pub const GRAPH_PANE: ScreenId = ScreenId("graph-pane");
/// A dialog of attachments (phase 8): a path prompt, rename, the reuse picker.
pub const ATTACH_DIALOG: ScreenId = ScreenId("attach-dialog");
/// The attachment viewer page: it covers the whole terminal while it is open.
pub const ATTACH_VIEWER: ScreenId = ScreenId("attach-viewer");
/// The hnote viewer page: the pages of a handwritten note.
pub const HNOTE: ScreenId = ScreenId("hnote");

pub struct ScreenSpec {
    pub id: ScreenId,
    /// The key-map rows that apply while this screen has the focus; `None` if it never has it.
    pub context: Option<Context>,
    pub render: fn(&mut App, &mut Frame, Rect),
    /// A pointer event inside the screen's area (or a drag that began there).
    pub mouse: fn(&mut App, MouseEvent, Rect) -> Vec<Command>,
    /// Typed or pasted text while focused and no key-map row matched.
    pub text: fn(&mut App, &str) -> Vec<Command>,
}

pub const SCREENS: &[ScreenSpec] = &[
    list::SCREEN,
    note::SCREEN,
    rows::HEADER,
    rows::STATUS,
    rows::COMMAND,
    find_bar::SCREEN,
    popup::SCREEN,
    strip::PROMPT,
    crate::graph::screen::SCREEN,
    crate::graph::screen::PANE,
    title::SCREEN,
    crate::attach::dialog::SCREEN,
    crate::attach::viewer::SCREEN,
    crate::hnotes::pane::SCREEN,
];

pub fn find(id: ScreenId) -> &'static ScreenSpec {
    SCREENS.iter().find(|screen| screen.id == id).expect("every screen id is registered")
}

pub(crate) fn no_mouse(_: &mut App, _: MouseEvent, _: Rect) -> Vec<Command> {
    Vec::new()
}

pub(crate) fn no_text(_: &mut App, _: &str) -> Vec<Command> {
    Vec::new()
}

/// Cuts `text` to `width` cells, ending in `…` when something was dropped.
pub(crate) fn fit(text: &str, width: usize) -> String {
    use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};
    if text.width() <= width {
        return text.to_owned();
    }
    let mut out = String::new();
    let mut used = 0;
    for c in text.chars() {
        let w = c.width().unwrap_or(0);
        if used + w + 1 > width {
            break;
        }
        out.push(c);
        used += w;
    }
    if width > 0 {
        out.push('…');
    }
    out
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn ids_are_unique() {
        let mut seen = HashSet::new();
        for screen in SCREENS {
            assert!(seen.insert(screen.id), "{:?} is registered twice", screen.id);
        }
    }

    #[test]
    fn fit_cuts_on_cell_width() {
        assert_eq!(fit("hello", 5), "hello");
        assert_eq!(fit("hello world", 6), "hello…");
        assert_eq!(fit("日本語のノート", 7), "日本語…");
        assert_eq!(fit("abc", 0), "");
    }
}
