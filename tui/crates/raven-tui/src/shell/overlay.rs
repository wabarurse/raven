//! What is drawn over the panes — the popup and the toasts — and the pointer's business with
//! the shell itself: popups take every press while open, and the borders between panes drag.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use raven_core::workspace::{self, Side};

use super::{Drag, Popup, close_popup, help, menu, palette, toast};
use crate::app::App;
use crate::event::Command;
use crate::screens::tabs;

/// Draws the popup, then the toasts, over whatever the screens drew.
pub fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    match &app.shell.popup {
        Some(Popup::Switcher(_) | Popup::Spotlight(_)) => palette::render(app, frame, area),
        Some(Popup::Menu(_)) => menu::render(app, frame, area),
        Some(Popup::Help { .. }) => help::render(app, frame, area),
        Some(Popup::LinkPicker(_)) => crate::links::render(app, frame, area),
        None => {}
    }
    if !app.shell.toasts.is_empty() {
        toast::render(app, frame, area);
    }
}

/// Typed or pasted text while a popup has the keyboard.
pub fn text(app: &mut App, text: &str) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Switcher(_) | Popup::Spotlight(_)) => palette::type_text(app, text),
        Some(Popup::LinkPicker(_)) => crate::links::type_text(app, text),
        // `?` opened the overlay and closes it again.
        Some(Popup::Help { .. }) if text == "?" => {
            close_popup(app);
            Vec::new()
        }
        _ => Vec::new(),
    }
}

/// The popup's keys (`popup.*` commands): arrows, Enter, Backspace.
pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Switcher(_) | Popup::Spotlight(_)) => palette::step(app, by),
        Some(Popup::Menu(_)) => menu::step(app, by.signum()),
        Some(Popup::Help { .. }) => help::scroll(app, by),
        Some(Popup::LinkPicker(_)) => crate::links::step(app, by),
        None => {}
    }
    Vec::new()
}

pub fn accept(app: &mut App, create: bool) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Switcher(_) | Popup::Spotlight(_)) => palette::accept(app, create),
        Some(Popup::Menu(_)) => menu::activate(app),
        Some(Popup::LinkPicker(_)) => crate::links::accept(app),
        Some(Popup::Help { .. }) => {
            close_popup(app);
            Vec::new()
        }
        None => Vec::new(),
    }
}

pub fn erase(app: &mut App) -> Vec<Command> {
    if matches!(app.shell.popup, Some(Popup::LinkPicker(_))) {
        return crate::links::erase(app);
    }
    palette::erase(app)
}

/// The pointer, before the screens see it. `None` leaves the event to them.
pub fn mouse(app: &mut App, event: MouseEvent) -> Option<Vec<Command>> {
    let screen = Rect::new(0, 0, app.size.0, app.size.1);
    let (column, row) = (event.column, event.row);
    if app.shell.popup.is_some() {
        let commands = match event.kind {
            MouseEventKind::Down(MouseButton::Left) => match &app.shell.popup {
                Some(Popup::Menu(_)) => menu::click(app, screen, column, row),
                Some(Popup::LinkPicker(_)) => crate::links::click(app, screen, column, row),
                Some(Popup::Switcher(_) | Popup::Spotlight(_)) => {
                    if palette::area(screen).0.contains(Position::new(column, row)) {
                        palette::click(app, screen, column, row)
                    } else {
                        close_popup(app);
                        Vec::new()
                    }
                }
                _ => {
                    if !help::area(screen).contains(Position::new(column, row)) {
                        close_popup(app);
                    }
                    Vec::new()
                }
            },
            MouseEventKind::Down(_) => {
                close_popup(app);
                Vec::new()
            }
            MouseEventKind::ScrollDown => super::overlay::step(app, 1),
            MouseEventKind::ScrollUp => super::overlay::step(app, -1),
            _ => Vec::new(),
        };
        return Some(commands);
    }
    let layout = app.layout();
    if let Some(drag) = app.shell.drag.clone() {
        return Some(match event.kind {
            MouseEventKind::Drag(_) => {
                match drag {
                    Drag::Explorer => {
                        if let Some(area) = layout.explorer {
                            // The width is kept when the border is let go.
                            let columns = (column + 1).saturating_sub(area.x);
                            app.shell.explorer_width =
                                Some(columns.clamp(super::EXPLORER_MIN, super::EXPLORER_MAX));
                            app.sync_viewport();
                        }
                    }
                    Drag::Split => {
                        let left = layout.status_bar.x;
                        let room = layout.status_bar.width.saturating_sub(1).max(1);
                        let second = (left + room).saturating_sub(column.clamp(left, left + room));
                        super::set_split_percent(app, (u32::from(second) * 100 / u32::from(room)) as u16);
                    }
                    Drag::Tab { id, from, .. } => {
                        let moved = (column, row) != from;
                        app.shell.drag = Some(Drag::Tab { id, from, moved });
                    }
                }
                Vec::new()
            }
            MouseEventKind::Up(_) => {
                app.shell.drag = None;
                match drag {
                    Drag::Explorer => match layout.explorer {
                        Some(area) => {
                            app.shell.explorer_width = None;
                            super::set_explorer_width(app, area.width)
                        }
                        None => Vec::new(),
                    },
                    Drag::Split => Vec::new(),
                    Drag::Tab { id, moved, .. } => drop_tab(app, &id, moved, column, row),
                }
            }
            _ => Vec::new(),
        });
    }
    if event.kind == MouseEventKind::Down(MouseButton::Left) {
        let at = Position::new(column, row);
        if layout.divider.is_some_and(|area| area.contains(at)) {
            app.shell.drag = Some(Drag::Split);
            return Some(Vec::new());
        }
        // The explorer's last column is its edge; rows keep it blank.
        if layout.explorer.is_some_and(|area| area.contains(at) && column + 1 == area.right() && row > 0) {
            app.shell.drag = Some(Drag::Explorer);
            return Some(Vec::new());
        }
    }
    None
}

/// A tab let go: in place it opens; on another tab it moves next to it (W4); over the panes it
/// opens in the split pane.
fn drop_tab(app: &mut App, id: &str, moved: bool, column: u16, row: u16) -> Vec<Command> {
    let layout = app.layout();
    let at = Position::new(column, row);
    if let Some(strip) = layout.tabs.filter(|strip| strip.contains(at)) {
        let target = tabs::cells(app, strip).into_iter().find(|cell| cell.contains(column));
        return match target {
            Some(cell) if cell.id != id => {
                let side = if column < cell.x + cell.width / 2 { Side::Before } else { Side::After };
                app.shell.workspace = workspace::reorder_tab(&app.shell.workspace, id, &cell.id, side);
                Vec::new()
            }
            Some(_) => super::open(app, id),
            _ => Vec::new(),
        };
    }
    let over_panes = layout.note.contains(at) || layout.other.is_some_and(|area| area.contains(at));
    if moved && over_panes { super::split_tab(app, id) } else { Vec::new() }
}
