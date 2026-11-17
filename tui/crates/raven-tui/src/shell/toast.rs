//! Messages (v1's toasts, S6): short notices on the command row (v2 §1), timed as
//! `toast.svelte.ts` times them; the newest is shown.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::Style;
use ratatui::widgets::{Block, Clear};

use crate::app::App;
use crate::screens::fit;

/// How long a toast stays; an error stays longer.
pub const TOAST_MS: u64 = 4000;
pub const ERROR_TOAST_MS: u64 = 6000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToastKind {
    Success,
    Error,
    Info,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Toast {
    pub kind: ToastKind,
    pub text: String,
    /// When it goes, on the app's clock.
    pub until: u64,
}

pub fn push(app: &mut App, kind: ToastKind, text: &str) {
    let ms = if kind == ToastKind::Error { ERROR_TOAST_MS } else { TOAST_MS };
    app.shell.toasts.push(Toast { kind, text: text.to_owned(), until: app.now + ms });
    app.request_draw();
}

pub fn success(app: &mut App, text: &str) {
    push(app, ToastKind::Success, text);
}

pub fn error(app: &mut App, text: &str) {
    push(app, ToastKind::Error, text);
}

pub fn info(app: &mut App, text: &str) {
    push(app, ToastKind::Info, text);
}

/// Draws the newest message on the last row of `area`: the command row of a page that draws
/// its own (the attachment viewer, until V6 gives it the shared rows).
pub fn render(app: &App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let Some(toast) = app.shell.toasts.last() else { return };
    if area.width < 4 || area.height == 0 {
        return;
    }
    let row = Rect { y: area.bottom() - 1, height: 1, ..area };
    let colour = match toast.kind {
        ToastKind::Success => theme.accent,
        ToastKind::Error => theme.danger,
        ToastKind::Info => theme.muted,
    };
    let base = Style::new().fg(colour).bg(theme.bg);
    frame.render_widget(Clear, row);
    frame.render_widget(Block::new().style(base), row);
    frame.buffer_mut().set_string(row.x + 1, row.y, fit(&toast.text, usize::from(row.width) - 2), base);
}
