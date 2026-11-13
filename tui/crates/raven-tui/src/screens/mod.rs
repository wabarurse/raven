//! The screen registry: the regions of the app shell (S1).
//!
//! A screen is a file here with a `SCREEN` entry: how it draws, what the pointer does in it and
//! which key-map context applies while it has the focus. The shell (`app.rs`) only knows the
//! registry — a phase that adds a pane, a popup or a tab kind adds a file and lists it in
//! [`SCREENS`].

pub mod complete;
pub mod explorer;
pub mod find_bar;
pub mod footer;
pub mod note;
pub mod panes;
pub mod popup;
pub mod ribbon;
pub mod settings;
pub mod status_bar;
pub mod strip;
pub mod tabs;
pub mod title;
pub mod toolbar;

use crossterm::event::MouseEvent;
use ratatui::Frame;
use ratatui::layout::Rect;

use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;

/// A screen's name. Compared by value; focus and layout refer to screens by it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ScreenId(pub &'static str);

pub const EXPLORER: ScreenId = ScreenId("explorer");
pub const NOTE: ScreenId = ScreenId("note");
/// The find bar: drawn by the note pane, a screen of its own for the focus and its keys.
pub const FIND: ScreenId = ScreenId("find");
pub const STATUS_BAR: ScreenId = ScreenId("status-bar");
/// The settings screen: it covers the whole terminal while it is open.
pub const SETTINGS: ScreenId = ScreenId("settings");
/// The ribbon down the left edge (S2).
pub const RIBBON: ScreenId = ScreenId("ribbon");
/// The tab strip above the panes (W1).
pub const TABS: ScreenId = ScreenId("tabs");
/// The pane that does not have the keyboard, while the split is open (W5).
pub const OTHER_PANE: ScreenId = ScreenId("other-pane");
/// The split pane's header: its note, its options, its close button.
pub const SPLIT_BAR: ScreenId = ScreenId("split-bar");
/// The border between the two panes.
pub const DIVIDER: ScreenId = ScreenId("divider");
/// What the main pane shows for a tab that is not a note, until its phase brings the screen.
pub const PLACEHOLDER: ScreenId = ScreenId("placeholder");
/// Whatever popup is open: the quick switcher, the spotlight, a menu, the key overlay.
pub const POPUP: ScreenId = ScreenId("popup");
/// The path prompt of "export pdf…": drawn by the note pane, a screen of its own for the focus
/// and its keys.
pub const EXPORT_PROMPT: ScreenId = ScreenId("export-prompt");
/// The graph tab (G17): the canvas, with its header and footer.
pub const GRAPH: ScreenId = ScreenId("graph");
/// The graph's settings pane: drawn by the graph screen, a screen of its own for the focus.
pub const GRAPH_PANE: ScreenId = ScreenId("graph-pane");
/// A dialog of attachments (phase 8): a path prompt, rename, the reuse picker, a row's actions.
pub const ATTACH_DIALOG: ScreenId = ScreenId("attach-dialog");
/// The attachment viewer: it covers the whole terminal while it is open.
pub const ATTACH_VIEWER: ScreenId = ScreenId("attach-viewer");
/// The "attachments" section: drawn by the explorer, a screen of its own for the focus.
pub const CATALOG: ScreenId = ScreenId("catalog");
/// A handwritten note in the main pane (phase 9), or "select a handwritten note".
pub const HNOTE: ScreenId = ScreenId("hnote");
/// The handwritten list's search field: drawn by the explorer, a screen of its own for the keys.
pub const HNOTE_SEARCH: ScreenId = ScreenId("hnote-search");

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
    explorer::SCREEN,
    note::SCREEN,
    status_bar::SCREEN,
    find_bar::SCREEN,
    settings::SCREEN,
    ribbon::SCREEN,
    tabs::SCREEN,
    panes::OTHER,
    panes::BAR,
    panes::EDGE,
    panes::STAND_IN,
    popup::SCREEN,
    strip::PROMPT,
    crate::graph::screen::SCREEN,
    crate::graph::screen::PANE,
    title::SCREEN,
    crate::attach::dialog::SCREEN,
    crate::attach::viewer::SCREEN,
    crate::attach::catalog::SCREEN,
    crate::hnotes::pane::SCREEN,
    crate::hnotes::pane::SEARCH,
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
