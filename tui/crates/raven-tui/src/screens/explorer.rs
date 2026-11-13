//! The explorer: the flat note list (X1) with its "+" (X6). Bookmarked notes first, then by
//! the `twozero.notes.sort` setting, as `NotesList.svelte` orders them. Sections, search, date
//! groups and the row menu belong to phase 5.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Paragraph, Wrap};
use raven_core::Note;
use unicode_width::UnicodeWidthStr;

use super::{EXPLORER, ScreenSpec, fit, footer, no_text};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: EXPLORER, context: Some(Context::Explorer), render, mouse, text: no_text };

/// Rows above the list: the header and a blank line.
pub const HEADER_ROWS: u16 = 2;
const WHEEL_ROWS: usize = 3;
pub const EMPTY: &str = "no notes yet. press + to write one.";
pub const BOOKMARK_MARK: &str = "★";
pub const PUBLIC_MARK: &str = "◍";

/// `twozero.notes.sort`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Sort {
    #[default]
    Updated,
    Created,
    Title,
}

impl Sort {
    pub fn from_setting(value: Option<&str>) -> Self {
        match value {
            Some("created") => Self::Created,
            Some("title") => Self::Title,
            _ => Self::Updated,
        }
    }
}

/// The order of the list: indexes into `notes`.
pub fn order(notes: &[Note], sort: Sort) -> Vec<usize> {
    let mut order: Vec<usize> = (0..notes.len()).collect();
    order.sort_by(|&a, &b| {
        let (a, b) = (&notes[a], &notes[b]);
        b.is_bookmarked.cmp(&a.is_bookmarked).then_with(|| match sort {
            Sort::Title => a.title.to_lowercase().cmp(&b.title.to_lowercase()),
            Sort::Updated => b.updated_at.cmp(&a.updated_at),
            Sort::Created => b.created_at.cmp(&a.created_at),
        })
    });
    order
}

#[derive(Clone, Debug, Default)]
pub struct State {
    /// The row the keyboard is on.
    pub selected: usize,
    /// The first row shown.
    pub offset: usize,
    pub hidden: bool,
    /// The selection moved since the last frame, so the next one scrolls it into view. Unset,
    /// the wheel is free to scroll the selection out of sight.
    pub follow: bool,
}

impl State {
    /// Moves the selection by `by` rows within `count`, saturating at both ends.
    pub fn step(&mut self, by: isize, count: usize) {
        let last = count.saturating_sub(1) as isize;
        self.selected = (self.selected as isize).saturating_add(by).clamp(0, last.max(0)) as usize;
        self.follow |= by != 0;
    }

    /// Puts the selection on `row` and has the list scroll to it.
    pub fn select(&mut self, row: usize) {
        self.selected = row;
        self.follow = true;
    }

    /// Keeps the scroll offset within `count` rows shown `rows` at a time, scrolling just
    /// enough to show the selection if it moved.
    pub fn reveal(&mut self, rows: usize, count: usize) {
        if rows == 0 {
            return;
        }
        if std::mem::take(&mut self.follow) {
            if self.selected < self.offset {
                self.offset = self.selected;
            } else if self.selected >= self.offset + rows {
                self.offset = self.selected + 1 - rows;
            }
        }
        self.offset = self.offset.min(count.saturating_sub(rows));
    }
}

/// The rows between the header and the footer.
fn list_area(area: Rect, footer: Rect) -> Rect {
    let top = HEADER_ROWS.min(area.height);
    Rect { y: area.y + top, height: area.height - top - footer.height, ..area }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let panel = Style::new().fg(theme.text).bg(theme.panel);
    frame.render_widget(Block::new().style(panel), area);
    if area.width < 6 || area.height == 0 {
        return;
    }
    let focused = app.focus == EXPLORER;

    // Header: the label, and the "+" at the right edge.
    let label = Span::styled(" notes", Style::new().fg(theme.muted).add_modifier(Modifier::BOLD));
    frame.render_widget(Line::from(label), Rect { height: 1, ..area });
    let plus = Rect { x: area.right() - 3, width: 3, height: 1, ..area };
    frame
        .render_widget(Span::styled(" + ", Style::new().fg(theme.accent).add_modifier(Modifier::BOLD)), plus);

    let foot = footer::area(app, area, HEADER_ROWS);
    footer::render(app, frame, foot, true);
    let list = list_area(area, foot);
    let count = app.list_len();
    if count == 0 {
        if app.loaded && list.height > 0 {
            let inner = Rect { x: list.x + 1, width: list.width - 2, ..list };
            frame.render_widget(
                Paragraph::new(EMPTY).style(Style::new().fg(theme.muted)).wrap(Wrap { trim: true }),
                inner,
            );
        }
        return;
    }

    let open_id = app.note.as_ref().map(|open| open.id.clone());
    let width = usize::from(list.width);
    for (row, index) in (app.explorer.offset..count).take(usize::from(list.height)).enumerate() {
        let Some(note) = app.listed(index) else { break };
        let is_open = open_id.as_deref() == Some(note.id.as_str());
        let is_cursor = index == app.explorer.selected;
        // The highlighted row is where the keyboard is while the list has the focus, the open note otherwise.
        let highlighted = if focused { is_cursor } else { is_open };
        let base = if highlighted { panel.bg(theme.hover) } else { panel };

        let mut marks = String::new();
        if note.is_bookmarked {
            marks.push_str(BOOKMARK_MARK);
        }
        if note.is_public {
            marks.push_str(PUBLIC_MARK);
        }
        let marks_width = if marks.is_empty() { 0 } else { marks.width() + 1 };
        let title = if note.title.is_empty() { "untitled" } else { note.title.as_str() };
        let title = fit(title, width.saturating_sub(2 + marks_width + 1));
        let gap = width.saturating_sub(2 + title.width() + marks_width + 1);
        let bar = if is_open { Span::styled("▎", base.fg(theme.accent)) } else { Span::styled(" ", base) };
        let title_style = if is_open { base.add_modifier(Modifier::BOLD) } else { base };
        let line = Line::from(vec![
            bar,
            Span::styled(" ", base),
            Span::styled(title, title_style),
            Span::styled(" ".repeat(gap + usize::from(marks_width > 0)), base),
            Span::styled(marks, base.fg(theme.muted)),
            Span::styled(" ", base),
        ]);
        frame.render_widget(line, Rect { y: list.y + row as u16, height: 1, ..list });
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    let foot = footer::area(app, area, HEADER_ROWS);
    let list = list_area(area, foot);
    let count = app.list_len();
    match event.kind {
        MouseEventKind::ScrollDown => {
            let rows = usize::from(list.height);
            app.explorer.offset = (app.explorer.offset + WHEEL_ROWS).min(count.saturating_sub(rows));
        }
        MouseEventKind::ScrollUp => app.explorer.offset = app.explorer.offset.saturating_sub(WHEEL_ROWS),
        MouseEventKind::Down(MouseButton::Left) => {
            if at.y == area.y && at.x + 3 >= area.right() {
                return app.run_command("note.new");
            }
            if foot.contains(at) {
                return footer::click(app, at, foot, true);
            }
            if list.contains(at) {
                let index = app.explorer.offset + usize::from(at.y - list.y);
                if index < count {
                    app.explorer.selected = index;
                    return app.run_command("explorer.open");
                }
            }
            app.set_focus(EXPLORER);
        }
        _ => {}
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(title: &str, bookmarked: bool, created: &str, updated: &str) -> Note {
        Note {
            id: title.to_owned(),
            title: title.to_owned(),
            content: String::new(),
            is_bookmarked: bookmarked,
            is_public: false,
            created_at: created.to_owned(),
            updated_at: updated.to_owned(),
        }
    }

    #[test]
    fn bookmarked_first_then_the_chosen_sort() {
        let notes = [
            note("beta", false, "2026-01-03", "2026-02-01"),
            note("Alpha", false, "2026-01-01", "2026-02-03"),
            note("gamma", true, "2026-01-02", "2026-02-02"),
        ];
        let titles =
            |sort| order(&notes, sort).into_iter().map(|i| notes[i].title.as_str()).collect::<Vec<_>>();
        assert_eq!(titles(Sort::Updated), ["gamma", "Alpha", "beta"]);
        assert_eq!(titles(Sort::Created), ["gamma", "beta", "Alpha"]);
        assert_eq!(titles(Sort::Title), ["gamma", "Alpha", "beta"]);
        assert_eq!(Sort::from_setting(Some("title")), Sort::Title);
        assert_eq!(Sort::from_setting(None), Sort::Updated);
        assert_eq!(Sort::from_setting(Some("nonsense")), Sort::Updated);
    }

    #[test]
    fn the_selection_stays_in_range_and_in_view() {
        let mut state = State::default();
        state.step(isize::MAX, 10);
        assert_eq!(state.selected, 9);
        state.reveal(4, 10);
        assert_eq!(state.offset, 6);
        state.step(isize::MIN, 10);
        state.reveal(4, 10);
        assert_eq!((state.selected, state.offset), (0, 0));
        state.step(1, 0);
        assert_eq!(state.selected, 0);
    }
}
