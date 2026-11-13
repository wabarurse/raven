//! The note pane: one note, edited in source mode on the editor core (E15–E18). The title is
//! shown above the text; renaming, live preview, reading mode and tabs come in later phases.

use crossterm::event::{KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Block;
use raven_core::Note;
use raven_core::editor::{Action, Editor, LineKind};

use super::{NOTE, ScreenSpec, fit};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::theme::Theme;

pub const SCREEN: ScreenSpec = ScreenSpec { id: NOTE, context: Some(Context::Editor), render, mouse, text };

pub const NO_FILE: &str = "no file is open";
/// The desktop's text column is 700 px wide with at least 32 px either side; in cells.
const TEXT_COLUMNS: u16 = 88;
const SIDE_PADDING: u16 = 4;
const WHEEL_ROWS: i32 = 3;
/// A second press on the same cell within this time is a double click, a third a triple.
const MULTI_CLICK_MS: u64 = 400;

/// The note that is open.
pub struct Open {
    pub id: String,
    pub title: String,
    pub editor: Editor,
    /// The editor revision the store has.
    pub saved_revision: u64,
    /// When the text last changed, if it has not been sent to the store since.
    pub dirty_at: Option<u64>,
    /// A save the store has not answered yet: its sequence number and the revision it carries.
    pub in_flight: Option<(u64, u64)>,
    last_click: Option<(u64, u16, u16, u8)>,
}

impl Open {
    pub fn new(note: &Note) -> Self {
        Self {
            id: note.id.clone(),
            title: note.title.clone(),
            editor: Editor::new(&note.content),
            saved_revision: 0,
            dirty_at: None,
            in_flight: None,
            last_click: None,
        }
    }

    /// The text differs from what the store has or is being sent.
    pub fn is_unsaved(&self) -> bool {
        let revision = self.editor.revision();
        revision != self.saved_revision && self.in_flight.map(|(_, sent)| sent) != Some(revision)
    }

    fn click_count(&mut self, now: u64, x: u16, y: u16) -> u8 {
        let count = match self.last_click {
            Some((at, last_x, last_y, count))
                if now.saturating_sub(at) <= MULTI_CLICK_MS && (last_x, last_y) == (x, y) =>
            {
                count % 3 + 1
            }
            _ => 1,
        };
        self.last_click = Some((now, x, y, count));
        count
    }
}

/// Where the title and the text go inside the pane.
pub struct Areas {
    pub title: Rect,
    pub text: Rect,
}

pub fn areas(area: Rect) -> Areas {
    let padding = if area.width >= TEXT_COLUMNS + 2 * SIDE_PADDING {
        (area.width - TEXT_COLUMNS) / 2
    } else if area.width >= 40 {
        SIDE_PADDING
    } else {
        1.min(area.width / 2)
    };
    let column = Rect { x: area.x + padding, width: area.width - 2 * padding, ..area };
    // A blank row above and below the title when there is room for them.
    let (title_row, text_row) = if area.height >= 8 { (1, 3) } else { (0, 1) };
    let text_row = text_row.min(area.height);
    Areas {
        title: Rect {
            y: area.y + title_row.min(area.height.saturating_sub(1)),
            height: 1.min(area.height),
            ..column
        },
        text: Rect { y: area.y + text_row, height: area.height - text_row, ..column },
    }
}

fn line_style(kind: LineKind, theme: &Theme) -> Style {
    let text = Style::new().fg(theme.text).bg(theme.bg);
    match kind {
        LineKind::Heading(_) => text.add_modifier(Modifier::BOLD),
        LineKind::FenceOpen | LineKind::FenceClose | LineKind::Rule => text.fg(theme.muted),
        LineKind::FenceBody => text.bg(theme.panel),
        LineKind::Quote => text.fg(theme.muted).add_modifier(Modifier::ITALIC),
        _ => text,
    }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    frame.render_widget(Block::new().style(base), area);
    let focused = app.focus == NOTE;
    let Some(open) = app.note.as_mut() else {
        if area.height > 0 {
            let middle = Rect { y: area.y + area.height / 2, height: 1, ..area };
            frame.render_widget(
                Line::styled(NO_FILE, base.fg(theme.muted)).alignment(Alignment::Center),
                middle,
            );
        }
        return;
    };
    let Areas { title, text } = areas(area);
    if title.height > 0 && title.width > 0 {
        let shown = if open.title.is_empty() { "untitled" } else { open.title.as_str() };
        let style = base.add_modifier(Modifier::BOLD);
        frame.render_widget(Line::styled(fit(shown, usize::from(title.width)), style), title);
    }
    if text.width < 2 || text.height == 0 {
        return;
    }
    open.editor.set_viewport(text.width, text.height);
    let view = open.editor.view();
    let buffer = frame.buffer_mut();
    for (y, row) in view.rows.iter().enumerate() {
        let y = text.y + y as u16;
        let style = line_style(row.kind, &theme);
        if matches!(row.kind, LineKind::FenceBody) {
            buffer.set_style(Rect { y, height: 1, ..text }, style);
        }
        buffer.set_stringn(text.x, y, &row.text, usize::from(text.width), style);
        if let Some((from, to)) = row.selected {
            let (from, to) = (from.min(text.width), to.min(text.width));
            buffer.set_style(
                Rect { x: text.x + from, y, width: to - from, height: 1 },
                Style::new().bg(theme.selection),
            );
        }
    }
    if focused && let Some((x, y)) = view.cursor {
        frame.set_cursor_position((text.x + x, text.y + y));
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let text = areas(area).text;
    let now = app.now;
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    if text.width == 0 || text.height == 0 {
        return Vec::new();
    }
    let x = event.column.saturating_sub(text.x).min(text.width - 1);
    let y = i32::from(event.row) - i32::from(text.y);
    let action = match event.kind {
        MouseEventKind::Down(MouseButton::Left) => {
            let y = y.clamp(0, i32::from(text.height) - 1) as u16;
            let count = open.click_count(now, x, y);
            let extend = event.modifiers.contains(KeyModifiers::SHIFT);
            app.set_focus(NOTE);
            Action::Click { x, y, count, extend }
        }
        MouseEventKind::Drag(MouseButton::Left) => Action::Drag { x, y },
        MouseEventKind::ScrollDown => Action::Scroll(WHEEL_ROWS),
        MouseEventKind::ScrollUp => Action::Scroll(-WHEEL_ROWS),
        _ => return Vec::new(),
    };
    app.edit(action)
}

/// Typed text is one character; anything longer came from a paste.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    let mut chars = text.chars();
    match (chars.next(), chars.next()) {
        (None, _) => Vec::new(),
        (Some(c), None) => app.edit(Action::Insert(c)),
        _ => app.edit(Action::Paste(text.to_owned())),
    }
}
