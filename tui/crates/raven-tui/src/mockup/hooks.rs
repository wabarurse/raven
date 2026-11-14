//! The two places the gallery reaches into the app: the layout (`shell::layout::compute`) and
//! the note's text column (`screens::note::areas`). Both read a value only the gallery sets, on
//! the UI thread; in a real run (and in every test of the app) it is unset and nothing changes.

use std::cell::Cell;

use ratatui::layout::Rect;

use crate::app::{App, Layout};

/// Where the explorer goes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Dock {
    /// Beside the note, as today.
    Docked,
    Hidden,
    /// Over the note, the note keeping its width; `true` while it is pulled out.
    Drawer(bool),
}

/// What the chrome around the note looks like in a full-screen variant.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Chrome {
    pub ribbon: bool,
    pub explorer: Dock,
    pub tabs: bool,
    pub status: bool,
    /// The text column's width in cells; `None` keeps the app's 88.
    pub text_columns: Option<u16>,
}

impl Chrome {
    pub const FULL: Chrome =
        Chrome { ribbon: true, explorer: Dock::Docked, tabs: true, status: true, text_columns: None };
    pub const ZEN: Chrome =
        Chrome { ribbon: false, explorer: Dock::Hidden, tabs: false, status: false, text_columns: None };
}

/// A text column so wide that the note only keeps its side padding.
pub const EDGE_TO_EDGE: u16 = 2000;

thread_local! {
    static CHROME: Cell<Option<Chrome>> = const { Cell::new(None) };
}

pub fn set(chrome: Option<Chrome>) {
    CHROME.with(|cell| cell.set(chrome));
}

pub fn get() -> Option<Chrome> {
    CHROME.with(Cell::get)
}

pub fn text_columns(default: u16) -> u16 {
    get().and_then(|chrome| chrome.text_columns).unwrap_or(default)
}

/// The app's layout with the gallery's chrome. The split pane is left as the app lays it out.
pub fn layout(app: &App, layout: Layout) -> Layout {
    let Some(chrome) = get() else { return layout };
    if layout.other.is_some() {
        return layout;
    }
    let (width, height) = app.size;
    let ribbon = layout.ribbon.filter(|_| chrome.ribbon);
    let ribbon_width = ribbon.map_or(0, |area| area.width);
    let explorer_width = layout.explorer.map_or(0, |area| area.width);
    let docked = if chrome.explorer == Dock::Docked { explorer_width } else { 0 };
    let left = (ribbon_width + docked).min(width);
    let right = width - left;
    let tabs = layout.tabs.filter(|_| chrome.tabs).map(|_| Rect::new(left, 0, right, 1));
    let top = u16::from(tabs.is_some());
    let explorer = match chrome.explorer {
        _ if explorer_width == 0 => None,
        Dock::Docked => Some(Rect::new(ribbon_width, 0, explorer_width, height)),
        // A drawer comes out under the tab strip.
        Dock::Drawer(true) => Some(Rect::new(ribbon_width, top, explorer_width, height - top)),
        _ => None,
    };
    let bottom = u16::from(chrome.status && height > top + 1);
    let status_bar =
        if bottom == 1 { Rect::new(left, height - 1, right, 1) } else { Rect::new(left, 0, 0, 0) };
    Layout {
        explorer,
        ribbon,
        tabs,
        status_bar,
        note: Rect::new(left, top, right, height.saturating_sub(top + bottom)),
        ..layout
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::screens::explorer::Sort;
    use crate::theme::Theme;

    fn app() -> App {
        App::new(Theme::truecolor(), Sort::default(), (160, 45))
    }

    #[test]
    fn unset_it_changes_nothing() {
        set(None);
        let app = app();
        assert_eq!(layout(&app, app.layout()), app.layout());
        assert_eq!(text_columns(88), 88);
    }

    #[test]
    fn zen_gives_the_note_every_cell_and_a_drawer_keeps_its_width() {
        let app = app();
        set(Some(Chrome::ZEN));
        let zen = app.layout();
        assert_eq!(zen.note, Rect::new(0, 0, 160, 45));
        assert!(zen.explorer.is_none() && zen.ribbon.is_none() && zen.tabs.is_none());
        set(Some(Chrome { explorer: Dock::Drawer(true), ..Chrome::FULL }));
        let drawer = app.layout();
        let explorer = drawer.explorer.expect("the drawer is out");
        assert!(drawer.note.x < explorer.right(), "the note runs under the drawer");
        set(Some(Chrome { text_columns: Some(EDGE_TO_EDGE), ..Chrome::FULL }));
        assert_eq!(text_columns(88), EDGE_TO_EDGE);
        set(None);
    }
}
