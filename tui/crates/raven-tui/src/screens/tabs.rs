//! The tab strip (W1–W4): back and forward, one tab per open item, "+" for a new note and the
//! note options button — the header row of `NoteScreen.svelte`. A tab is pressed to open,
//! dragged onto another to move, dragged onto the editor to split; a right click opens its menu.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::workspace::Direction;
use unicode_width::UnicodeWidthStr;

use super::{ScreenSpec, TABS, fit, no_text};
use crate::app::App;
use crate::event::Command;
use crate::shell::{self, Drag, MenuKind};

pub const SCREEN: ScreenSpec = ScreenSpec { id: TABS, context: None, render, mouse, text: no_text };

pub const BACK_MARK: &str = "←";
pub const FORWARD_MARK: &str = "→";
pub const CLOSE_MARK: &str = "×";
pub const MENU_MARK: &str = "⋯";
/// ` ← → `: the two history buttons.
const NAV_WIDTH: u16 = 5;
/// Kept free at the right for "+" and the options button.
const TAIL_WIDTH: u16 = 7;
/// A tab's title is cut to this many cells.
const TITLE_MAX: usize = 24;

/// One tab on the strip.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Cell {
    pub id: String,
    pub title: String,
    pub x: u16,
    /// ` title × `: without the separator after it.
    pub width: u16,
}

impl Cell {
    pub fn contains(&self, column: u16) -> bool {
        column >= self.x && column < self.x + self.width
    }
    /// The column of the tab's close button.
    pub fn close(&self) -> u16 {
        self.x + self.width - 2
    }
}

/// Where everything on the strip is.
pub struct Strip {
    pub cells: Vec<Cell>,
    /// The first tab shown.
    pub offset: usize,
    /// The column of "+".
    pub plus: u16,
    /// The column of the options button, when a note is open.
    pub menu: Option<u16>,
}

pub fn strip(app: &App, area: Rect) -> Strip {
    let tabs = &app.shell.workspace.tabs;
    let titles: Vec<String> = tabs.iter().map(|id| fit(&shell::tab_title(app, id), TITLE_MAX)).collect();
    let widths: Vec<u16> = titles.iter().map(|title| title.width() as u16 + 4).collect();
    let room = area.width.saturating_sub(NAV_WIDTH + TAIL_WIDTH);
    // The active tab stays in view: start no later than it, and far enough along that it fits.
    let active = app.shell.workspace.active.as_ref().and_then(|id| tabs.iter().position(|tab| tab == id));
    let mut offset = app.shell.tab_offset.min(tabs.len().saturating_sub(1));
    if let Some(active) = active {
        offset = offset.min(active);
        let span = |from: usize| widths[from..=active].iter().map(|width| width + 1).sum::<u16>();
        while offset < active && span(offset) > room {
            offset += 1;
        }
    }
    let mut cells = Vec::new();
    let mut x = area.x + NAV_WIDTH;
    for (index, id) in tabs.iter().enumerate().skip(offset) {
        let width = widths[index].min(room.max(4));
        if x + width > area.x + NAV_WIDTH + room && !cells.is_empty() {
            break;
        }
        cells.push(Cell { id: id.clone(), title: titles[index].clone(), x, width });
        x += width + 1;
    }
    let menu = (app.note.is_some() && area.width >= NAV_WIDTH + TAIL_WIDTH).then(|| area.right() - 2);
    Strip { cells, offset, plus: (x + 1).min(area.right().saturating_sub(4)), menu }
}

pub fn cells(app: &App, area: Rect) -> Vec<Cell> {
    strip(app, area).cells
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.muted).bg(theme.panel);
    frame.render_widget(Block::new().style(base), area);
    if area.width < NAV_WIDTH + TAIL_WIDTH || area.height == 0 {
        return;
    }
    let strip = strip(app, area);
    app.shell.tab_offset = strip.offset;
    let workspace = &app.shell.workspace;
    let dim = base.add_modifier(Modifier::DIM);
    let live = base.fg(theme.text);
    let buffer = frame.buffer_mut();
    buffer.set_string(area.x + 1, area.y, BACK_MARK, if workspace.back.is_empty() { dim } else { live });
    buffer.set_string(
        area.x + 3,
        area.y,
        FORWARD_MARK,
        if workspace.forward.is_empty() { dim } else { live },
    );
    for cell in &strip.cells {
        let active = workspace.active.as_deref() == Some(cell.id.as_str());
        let style =
            if active { Style::new().fg(theme.text).bg(theme.bg).add_modifier(Modifier::BOLD) } else { base };
        buffer.set_style(Rect { x: cell.x, y: area.y, width: cell.width, height: 1 }, style);
        buffer.set_string(
            cell.x + 1,
            area.y,
            fit(&cell.title, usize::from(cell.width.saturating_sub(4))),
            style,
        );
        // A note with a refine carries its mark on the tab (`refine-tab-mark`), in the blank
        // before the title.
        if let Some(mark) = crate::refine::tab_mark(app, &cell.id) {
            buffer.set_string(cell.x, area.y, mark, style.fg(theme.accent));
        }
        buffer.set_string(
            cell.close(),
            area.y,
            CLOSE_MARK,
            style.fg(theme.muted).remove_modifier(Modifier::BOLD),
        );
        if cell.x + cell.width < area.right() {
            buffer.set_string(cell.x + cell.width, area.y, "│", base.fg(theme.border));
        }
    }
    buffer.set_string(strip.plus, area.y, "+", base.fg(theme.accent).add_modifier(Modifier::BOLD));
    if let Some(x) = strip.menu {
        buffer.set_string(x, area.y, MENU_MARK, live);
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let column = event.column;
    let strip = strip(app, area);
    let cell = strip.cells.iter().find(|cell| cell.contains(column)).cloned();
    match event.kind {
        MouseEventKind::Down(MouseButton::Left) => {
            if column <= area.x + 1 {
                return shell::travel(app, Direction::Back);
            }
            if column >= area.x + 2 && column <= area.x + 4 {
                return shell::travel(app, Direction::Forward);
            }
            if let Some(cell) = cell {
                if column == cell.close() {
                    return shell::close_tab(app, &cell.id);
                }
                // Opened when the button comes up in place; a drag moves or splits it instead.
                app.shell.drag = Some(Drag::Tab { id: cell.id, from: (column, event.row), moved: false });
                return Vec::new();
            }
            if column.abs_diff(strip.plus) <= 1 {
                return app.run_command("note.new");
            }
            if strip.menu.is_some_and(|x| column.abs_diff(x) <= 1) {
                return app.run_command("note.menu");
            }
            Vec::new()
        }
        MouseEventKind::Down(MouseButton::Right) => {
            if let Some(cell) = cell {
                shell::menu::open(app, MenuKind::Tab { id: cell.id }, (column, area.y + 1));
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}
