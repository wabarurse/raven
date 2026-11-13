//! The status bar under the note (W9): backlinks, mode name, words, characters — the same
//! fields in the same order as `NoteScreen.svelte`. A message (a failed save) shows on the left.

use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::Style;
use ratatui::text::{Line, Span};
use ratatui::widgets::Block;
use raven_core::editor::Mode;
use unicode_width::UnicodeWidthStr;

use super::{STATUS_BAR, ScreenSpec, fit, no_mouse, no_text};
use crate::app::App;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: STATUS_BAR, context: None, render, mouse: no_mouse, text: no_text };

/// The mode's name as the desktop's status bar spells it.
pub const fn mode_label(mode: Mode) -> &'static str {
    match mode {
        Mode::Live => "live preview",
        Mode::Source => "source mode",
        Mode::Reading => "reading",
    }
}
const GAP: &str = "   ";

/// The fields of the open note, left to right.
pub fn fields(app: &App) -> Vec<String> {
    let Some(open) = &app.note else { return Vec::new() };
    let mut fields = Vec::with_capacity(4);
    // Backlinks come from the knowledge index (`App::index`); phase 6 (K9) fills the field.
    // Until then it is left out rather than shown as a zero that may be wrong.
    if let Some(backlinks) = app.backlinks {
        fields.push(format!("{backlinks} backlinks"));
    }
    fields.push(mode_label(open.editor.mode()).to_owned());
    fields.push(format!("{} words", open.editor.word_count()));
    // `content.length` on the desktop: UTF-16 units.
    fields.push(format!("{} characters", open.editor.utf16_len()));
    fields
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let style = Style::new().fg(theme.muted).bg(theme.bg);
    frame.render_widget(Block::new().style(style), area);
    if area.width < 4 {
        return;
    }
    let inner = Rect { x: area.x + 1, width: area.width - 2, ..area };
    let right = fields(app).join(GAP);
    let right = fit(&right, usize::from(inner.width));
    let room = usize::from(inner.width).saturating_sub(right.width() + 2);
    if let Some(notice) = &app.notice
        && room > 0
    {
        frame.render_widget(Span::styled(fit(notice, room), style.fg(theme.danger)), inner);
    }
    frame.render_widget(Line::from(right).alignment(Alignment::Right), inner);
}
