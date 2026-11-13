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
const TIGHT_GAP: &str = "  ";

/// The fields of the open note, left to right.
pub fn fields(app: &App) -> Vec<String> {
    let Some(open) = &app.note else { return Vec::new() };
    let mut fields = Vec::with_capacity(4);
    // Backlinks come from the knowledge index (`App::index`, K9).
    fields.push(format!("{} backlinks", app.index.backlinks(&open.id)));
    fields.push(mode_label(open.editor.mode()).to_owned());
    fields.push(format!("{} words", open.editor.word_count()));
    // `content.length` on the desktop: UTF-16 units.
    fields.push(format!("{} characters", open.editor.utf16_len()));
    fields
}

/// The fields in `room` cells: closer together when they do not fit, and then fewer of them.
/// The backlink count leaves first, then the counts from the right; the mode's name stays (cut
/// short by the caller if it must be).
fn fitted(mut fields: Vec<String>, room: usize) -> String {
    let wide = fields.join(GAP);
    if wide.width() <= room {
        return wide;
    }
    let mut leaving = [0, usize::MAX, usize::MAX].into_iter();
    while fields.len() > 1 && fields.join(TIGHT_GAP).width() > room {
        let at = leaving.next().unwrap_or(usize::MAX).min(fields.len() - 1);
        fields.remove(at);
    }
    fields.join(TIGHT_GAP)
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let style = Style::new().fg(theme.muted).bg(theme.bg);
    frame.render_widget(Block::new().style(style), area);
    if area.width < 4 {
        return;
    }
    let inner = Rect { x: area.x + 1, width: area.width - 2, ..area };
    // What went wrong is said in full before the counts are.
    let notice = app.notice.as_ref().map_or(0, |notice| notice.width() + 2);
    let right = fitted(fields(app), usize::from(inner.width).saturating_sub(notice));
    let right = fit(&right, usize::from(inner.width));
    let room = usize::from(inner.width).saturating_sub(right.width() + 2);
    if let Some(notice) = &app.notice
        && room > 0
    {
        frame.render_widget(Span::styled(fit(notice, room), style.fg(theme.danger)), inner);
    }
    frame.render_widget(Line::from(right).alignment(Alignment::Right), inner);
}
