//! What is drawn over the page — the popup — and the pointer's business with it: a popup takes
//! every press while it is open.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};

use super::{Popup, close_popup, help, palette};
use crate::app::App;
use crate::event::Command;

/// Draws the popup over whatever the page drew (the page area: the two rows stay visible).
pub fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    match &app.shell.popup {
        Some(Popup::Spotlight(_)) => palette::render(app, frame, area),
        Some(Popup::Help { .. }) => help::render(app, frame, area),
        Some(Popup::Peek { .. }) => render_peek(app, frame, area),
        None => {}
    }
}

/// `K` (v2 V5): the linked note's text in a box over the page, as plain lines.
fn render_peek(app: &App, frame: &mut Frame, screen: Rect) {
    use ratatui::style::Style;
    use ratatui::widgets::{Block, Borders, Clear};
    let Some(Popup::Peek { title, lines, scroll }) = &app.shell.popup else { return };
    let theme = &app.theme;
    let area = help::area(screen);
    if area.width < 16 || area.height < 4 {
        return;
    }
    let base = Style::new().fg(theme.text).bg(theme.panel);
    frame.render_widget(Clear, area);
    let name = if title.is_empty() { "untitled" } else { title.as_str() };
    let block = Block::new()
        .borders(Borders::ALL)
        .border_style(base.fg(theme.muted))
        .title(format!(" {} ", crate::screens::fit(name, usize::from(area.width - 4))))
        .title_style(base.fg(theme.muted))
        .style(base);
    frame.render_widget(block, area);
    let width = usize::from(area.width - 4);
    let rows = usize::from(area.height - 2);
    let buffer = frame.buffer_mut();
    for (row, line) in lines.iter().skip(*scroll).take(rows).enumerate() {
        buffer.set_string(area.x + 2, area.y + 1 + row as u16, crate::screens::fit(line, width), base);
    }
}

/// Scrolls the peek popup, stopping at its last line.
fn scroll_peek(app: &mut App, by: isize) {
    let rows = usize::from(help::area(Rect::new(0, 0, app.size.0, app.size.1)).height.saturating_sub(2));
    if let Some(Popup::Peek { lines, scroll, .. }) = &mut app.shell.popup {
        let last = lines.len().saturating_sub(rows);
        *scroll = (*scroll as isize + by).clamp(0, last as isize) as usize;
    }
}

/// Typed or pasted text while a popup has the keyboard.
pub fn text(app: &mut App, text: &str) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Spotlight(_)) => palette::type_text(app, text),
        // `?`, `q` closed what `?` opened; `j` / `k` scroll it.
        Some(Popup::Help { .. }) => {
            match text {
                "?" | "q" => close_popup(app),
                "j" => help::scroll(app, 1),
                "k" => help::scroll(app, -1),
                _ => {}
            }
            Vec::new()
        }
        Some(Popup::Peek { .. }) => {
            match text {
                "q" | "K" => close_popup(app),
                "j" => scroll_peek(app, 1),
                "k" => scroll_peek(app, -1),
                _ => {}
            }
            Vec::new()
        }
        None => Vec::new(),
    }
}

/// The popup's keys (`popup.*` commands): arrows, Enter, Backspace.
pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Spotlight(_)) => palette::step(app, by),
        Some(Popup::Help { .. }) => help::scroll(app, by),
        Some(Popup::Peek { .. }) => scroll_peek(app, by),
        None => {}
    }
    Vec::new()
}

pub fn accept(app: &mut App) -> Vec<Command> {
    match &app.shell.popup {
        Some(Popup::Spotlight(_)) => palette::accept(app),
        Some(Popup::Help { .. } | Popup::Peek { .. }) => {
            close_popup(app);
            Vec::new()
        }
        None => Vec::new(),
    }
}

pub fn erase(app: &mut App) -> Vec<Command> {
    palette::erase(app)
}

/// The pointer, before the page sees it. `None` leaves the event to the page.
pub fn mouse(app: &mut App, event: MouseEvent) -> Option<Vec<Command>> {
    app.shell.popup.as_ref()?;
    let screen = app.layout().page;
    let (column, row) = (event.column, event.row);
    let commands = match event.kind {
        MouseEventKind::Down(MouseButton::Left) => match &app.shell.popup {
            Some(Popup::Spotlight(_)) => {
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
        MouseEventKind::ScrollDown => step(app, 1),
        MouseEventKind::ScrollUp => step(app, -1),
        _ => Vec::new(),
    };
    Some(commands)
}
