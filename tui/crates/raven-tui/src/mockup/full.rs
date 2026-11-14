//! Section 2: full screen within the terminal. The app already takes every cell of the window
//! (alternate screen, no outer margin); what leaves space empty is the note's 88-cell text column
//! (centred in a wide pane) and the chrome around it. Each variant changes the REAL layout
//! through `hooks::layout`, so the panes, popups and mouse keep working.

use std::io::Write as _;

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use ratatui::Frame;
use ratatui::style::Style;

use super::hooks::{Chrome, Dock, EDGE_TO_EDGE};
use super::{Section, Variant};
use crate::app::App;
use crate::event::{Command, Event};
use crate::screens::{self, EXPLORER, NOTE};
use crate::shell::toast;

pub const SECTION: Section = Section {
    key: '2',
    name: "full screen",
    variants: &[
        Variant {
            name: "fill the width",
            idea: "today's layout, but the text column is no longer capped at 88 cells: lines run to the pane's edge",
            keys: "ctrl-t: compare with today's 88-cell column · everything else as today",
        },
        Variant {
            name: "zen, centred column",
            idea: "one key hides ribbon, explorer, tabs and status; the note fills the terminal in a calm 88-cell column",
            keys: "ctrl-t: zen on/off · ctrl-o switch note · ctrl-k search · popups still float on top",
        },
        Variant {
            name: "zen, edge to edge",
            idea: "zen with no column cap: every cell of the terminal is text, 4 cells of padding either side",
            keys: "ctrl-t: zen on/off · ctrl-o switch note",
        },
        Variant {
            name: "explorer as a drawer",
            idea: "the explorer slides over the note instead of pushing it; the note keeps the full width",
            keys: "ctrl-\\ (or ctrl-j): pull the drawer out · enter opens and closes it · esc closes",
        },
        Variant {
            name: "progressive collapse",
            idea: "one key folds the chrome away a layer at a time: ribbon → explorer → tabs → status → back",
            keys: "ctrl-t: next level (the toast names it)",
        },
        Variant {
            name: "tabs-only chrome",
            idea: "a browser-like frame: just the tab strip; word count and mode move into it; no ribbon, explorer, status",
            keys: "ctrl-o: switch note (stands in for the explorer) · ctrl-tab next tab",
        },
        Variant {
            name: "status on demand",
            idea: "everything as today except the status line, which appears for a few seconds when asked",
            keys: "ctrl-t: show the status line for 4 s",
        },
        Variant {
            name: "ask the terminal",
            idea: "C's zen plus asking the terminal window itself to go full screen (xterm window op CSI 10;1 t)",
            keys: "ctrl-t: zen + full-screen request · apple terminal ignores the request: use ⌃⌘F there",
        },
    ],
};

const FILL: usize = 0;
const ZEN: usize = 1;
const ZEN_EDGE: usize = 2;
const DRAWER: usize = 3;
const COLLAPSE: usize = 4;
const TABS_ONLY: usize = 5;
const ON_DEMAND: usize = 6;
const TERMINAL: usize = 7;

const LEVELS: [&str; 5] =
    ["everything", "no ribbon", "no ribbon, no explorer", "no tabs either", "just the note (zen)"];

pub struct State {
    /// A: today's 88-cell column, for comparison.
    capped: bool,
    zen: bool,
    drawer: bool,
    level: usize,
    status_until: Option<u64>,
    /// H: whether the terminal was asked to go full screen.
    asked: bool,
}

impl Default for State {
    fn default() -> Self {
        Self { capped: false, zen: true, drawer: false, level: 0, status_until: None, asked: false }
    }
}

impl State {
    pub fn reset(&mut self) {
        if self.asked {
            leave_full_screen();
        }
        *self = Self::default();
    }

    pub fn deadline(&self) -> Option<u64> {
        self.status_until
    }

    pub fn tick(&mut self, now: u64) -> bool {
        if self.status_until.is_some_and(|until| now >= until) {
            self.status_until = None;
            return true;
        }
        false
    }

    pub fn finish(&mut self) {
        if self.asked {
            leave_full_screen();
            self.asked = false;
        }
    }
}

fn leave_full_screen() {
    let mut out = std::io::stdout();
    let _ = out.write_all(b"\x1b[10;0t").and_then(|()| out.flush());
}

/// The chrome of `variant` in its current state.
pub fn chrome(st: &State, variant: usize, now: u64) -> Chrome {
    let full = Chrome::FULL;
    match variant {
        FILL => Chrome { text_columns: (!st.capped).then_some(EDGE_TO_EDGE), ..full },
        ZEN if st.zen => Chrome::ZEN,
        ZEN_EDGE | TERMINAL if st.zen => Chrome { text_columns: Some(EDGE_TO_EDGE), ..Chrome::ZEN },
        DRAWER => Chrome { explorer: Dock::Drawer(st.drawer), ..full },
        COLLAPSE => Chrome {
            ribbon: st.level < 1,
            explorer: if st.level < 2 { Dock::Docked } else { Dock::Hidden },
            tabs: st.level < 3,
            status: st.level < 4,
            text_columns: None,
        },
        TABS_ONLY => Chrome { ribbon: false, explorer: Dock::Hidden, status: false, ..full },
        ON_DEMAND => Chrome { status: st.status_until.is_some_and(|until| now < until), ..full },
        _ => full,
    }
}

fn is_ctrl(key: &KeyEvent, c: char) -> bool {
    key.code == KeyCode::Char(c) && key.modifiers.contains(KeyModifiers::CONTROL)
}

/// One key: `None` hands it to the app unchanged.
pub fn on_key(
    st: &mut State,
    variant: usize,
    app: &mut App,
    key: KeyEvent,
    now: u64,
) -> Option<Vec<Command>> {
    if key.kind == KeyEventKind::Release {
        return None;
    }
    if variant == DRAWER {
        // The explorer's toggle keys pull the drawer out instead of docking it.
        if is_ctrl(&key, '\\') || is_ctrl(&key, '4') || is_ctrl(&key, 'j') {
            st.drawer = !st.drawer;
            app.explorer.hidden = false;
            super::hooks::set(Some(chrome(st, variant, now)));
            app.set_focus(if st.drawer { EXPLORER } else { NOTE });
            app.request_draw();
            return Some(Vec::new());
        }
        if st.drawer && app.focus == EXPLORER && app.shell.popup.is_none() {
            match key.code {
                KeyCode::Esc => {
                    st.drawer = false;
                    super::hooks::set(Some(chrome(st, variant, now)));
                    app.set_focus(NOTE);
                    app.request_draw();
                    return Some(Vec::new());
                }
                KeyCode::Enter | KeyCode::Right => {
                    let commands = app.update(Event::Key(key), now);
                    st.drawer = false;
                    super::hooks::set(Some(chrome(st, variant, now)));
                    app.set_focus(NOTE);
                    app.request_draw();
                    return Some(commands);
                }
                _ => return None,
            }
        }
        return None;
    }
    if !is_ctrl(&key, 't') {
        return None;
    }
    match variant {
        FILL => {
            st.capped = !st.capped;
            toast::info(app, if st.capped { "today: 88-cell column" } else { "filled: no column cap" });
        }
        ZEN | ZEN_EDGE => st.zen = !st.zen,
        TERMINAL => {
            st.zen = !st.zen;
            let mut out = std::io::stdout();
            let request: &[u8] = if st.zen { b"\x1b[10;1t" } else { b"\x1b[10;0t" };
            let _ = out.write_all(request).and_then(|()| out.flush());
            st.asked = st.zen;
            toast::info(app, "asked the terminal (CSI 10;1 t) · apple terminal: ⌃⌘F");
        }
        COLLAPSE => {
            st.level = (st.level + 1) % LEVELS.len();
            toast::info(app, LEVELS[st.level]);
        }
        ON_DEMAND => st.status_until = Some(now + 4000),
        _ => toast::info(app, "nothing to toggle here: ctrl-o switches notes"),
    }
    super::hooks::set(Some(chrome(st, variant, now)));
    if app.layout().explorer.is_none() && app.focus == EXPLORER {
        app.set_focus(NOTE);
    }
    app.request_draw();
    Some(Vec::new())
}

/// Before the variant is shown: the explorer must be there for the layout to take or hide.
pub fn enter(st: &mut State, variant: usize, app: &mut App, now: u64) {
    app.explorer.hidden = false;
    super::hooks::set(Some(chrome(st, variant, now)));
    if app.layout().explorer.is_none() && app.focus == EXPLORER {
        app.set_focus(NOTE);
    }
}

/// What the app does not draw itself: the drawer on top, the status in the tab strip.
pub fn draw(st: &State, variant: usize, app: &mut App, frame: &mut Frame) {
    let layout = app.layout();
    if variant == DRAWER
        && st.drawer
        && let Some(explorer) = layout.explorer
    {
        (screens::find(EXPLORER).render)(app, frame, explorer);
        // A shadow line at the drawer's edge.
        let x = explorer.right();
        if x < frame.area().right() {
            let style = Style::new().fg(app.theme.accent).bg(app.theme.bg);
            for y in explorer.top()..explorer.bottom() {
                frame.buffer_mut().set_string(x, y, "▏", style);
            }
        }
    }
    if variant == TABS_ONLY
        && let Some(tabs) = layout.tabs
    {
        let text = screens::status_bar::fields(app).join(" · ");
        let width = unicode_width::UnicodeWidthStr::width(text.as_str()) as u16;
        let x = tabs.right().saturating_sub(width + 8);
        if x > tabs.x + tabs.width / 2 {
            frame.buffer_mut().set_string(
                x,
                tabs.y,
                &text,
                Style::new().fg(app.theme.muted).bg(app.theme.panel),
            );
        }
    }
}
