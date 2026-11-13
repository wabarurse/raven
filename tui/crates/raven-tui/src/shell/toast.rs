//! Toasts (S6): short notices in the bottom-right corner, as `toast.svelte.ts` times them.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::Style;
use ratatui::widgets::{Block, Clear};
use unicode_width::UnicodeWidthStr;

use crate::app::App;
use crate::screens::fit;

/// How long a toast stays; an error stays longer.
pub const TOAST_MS: u64 = 4000;
pub const ERROR_TOAST_MS: u64 = 6000;
/// The newest toasts shown at once.
const SHOWN: usize = 4;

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

/// Draws the toasts over the bottom-right corner, newest lowest, above the status bar.
pub fn render(app: &App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    if area.width < 12 || area.height < 4 {
        return;
    }
    let room = usize::from(area.width - 4).min(60);
    let mut y = area.bottom().saturating_sub(2);
    for toast in app.shell.toasts.iter().rev().take(SHOWN) {
        if y <= area.y {
            break;
        }
        let mark = match toast.kind {
            ToastKind::Success => "✓",
            ToastKind::Error => "!",
            ToastKind::Info => "·",
        };
        let text = fit(&toast.text, room.saturating_sub(4));
        let width = (text.width() + 5) as u16;
        let row = Rect { x: area.right() - width - 1, y, width, height: 1 };
        let colour = match toast.kind {
            ToastKind::Success => theme.accent,
            ToastKind::Error => theme.danger,
            ToastKind::Info => theme.muted,
        };
        let base = Style::new().fg(theme.text).bg(theme.hover);
        frame.render_widget(Clear, row);
        frame.render_widget(Block::new().style(base), row);
        let buffer = frame.buffer_mut();
        buffer.set_string(row.x + 1, y, mark, base.fg(colour));
        buffer.set_string(row.x + 3, y, &text, base);
        y = y.saturating_sub(1);
    }
}
