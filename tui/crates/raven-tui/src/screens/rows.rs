//! The rows every page shares (v2 §1): the **status row** (the mode and where you are on the
//! left, what the keys do here on the right) and the **command row** under it (`:` / `/` while
//! typed, a `y/n` question, else the newest message — v1's toasts and notices). Also the editor
//! page's header (`‹ notes`, the title, sync) until V5 draws its own.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::editor::Mode as ViewMode;
use unicode_width::UnicodeWidthStr;

use super::list::ListMode;
use super::{COMMAND_ROW, PAGE_HEADER, STATUS_ROW, ScreenSpec, fit, no_mouse, no_text};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::shell::row::Kind;
use crate::shell::{Page, Popup, ToastKind, top};

pub const HEADER: ScreenSpec =
    ScreenSpec { id: PAGE_HEADER, context: None, render: render_header, mouse: header_mouse, text: no_text };
pub const STATUS: ScreenSpec =
    ScreenSpec { id: STATUS_ROW, context: None, render: render_status, mouse: no_mouse, text: no_text };
pub const COMMAND: ScreenSpec = ScreenSpec {
    id: COMMAND_ROW,
    context: Some(Context::CommandRow),
    render: render_command,
    mouse: no_mouse,
    text: crate::shell::row::type_text,
};

/// The editor header's way back.
pub const BACK: &str = "‹ notes";
const GAP: &str = "  ";

/// The view mode's name as the editor's status row says it.
pub const fn view_mode_label(mode: ViewMode) -> &'static str {
    match mode {
        ViewMode::Live => "live preview",
        ViewMode::Source => "source mode",
        ViewMode::Reading => "reading",
    }
}

/// The open note's fields, as v1's status bar had them: backlinks, view mode, words.
pub fn note_fields(app: &App) -> Vec<String> {
    let Some(open) = &app.note else { return Vec::new() };
    vec![
        format!("{} backlinks", app.index.backlinks(&open.id)),
        view_mode_label(open.editor.mode()).to_owned(),
        format!("{} words", open.editor.word_count()),
    ]
}

/// The left of the status row: the mode, then where you are.
pub fn status_left(app: &App) -> String {
    if let Some(popup) = &app.shell.popup {
        return match popup {
            Popup::Help { .. } => "HELP".to_owned(),
            Popup::Share(_) => "SHARE".to_owned(),
            Popup::Peek { title, .. } => format!("PEEK{GAP}{title}"),
        };
    }
    let editor = crate::vim_editor::active(app);
    let pending = if editor { crate::vim_editor::showcmd(app) } else { app.shell.pending.shown() };
    let mut out = match top(app) {
        _ if editor => crate::vim_editor::label(crate::vim_editor::mode(app)).to_owned(),
        // The attachment viewer and the hnote pages (V6): VIEW, or VISUAL with lines selected.
        Page::Viewer | Page::Hnote(_) if app.mode() != crate::keymap::Mode::Visual => "VIEW".to_owned(),
        _ => app.mode().label().to_owned(),
    };
    match top(app) {
        Page::List => {
            let count = app.list.rows.len();
            if count > 0 {
                out.push_str(&format!("{GAP}{}/{count}", app.list.selected + 1));
            }
            if let Some(backlinks) = &app.list.backlinks {
                let title = if backlinks.title.is_empty() { "untitled" } else { backlinks.title.as_str() };
                out.push_str(&format!("{GAP}→ {title}"));
            }
            let filter = app.list.filter.trim();
            if !filter.is_empty() && app.shell.row.input.is_none() {
                out.push_str(&format!("{GAP}/{filter}"));
            }
        }
        Page::Editor => {
            if let Some(open) = &app.note {
                let rope = open.editor.rope();
                let head = app.vim.engine.cursor_offset(&open.editor).min(rope.len_chars());
                let line = rope.char_to_line(head);
                let column = head - rope.line_to_char(line);
                out.push_str(&format!("{GAP}ln {}, col {}", line + 1, column + 1));
            }
        }
        Page::Hnote(_) | Page::Viewer => {}
        Page::Graph => out = crate::graph::screen::status_left(app),
    }
    if !pending.is_empty() {
        out.push_str(&format!("{GAP}{pending}"));
    }
    out
}

/// What the keys do here, most useful first; the status row shows as many as fit.
pub fn hints(app: &App) -> Vec<String> {
    let owned = |items: &[&str]| items.iter().map(|item| (*item).to_owned()).collect::<Vec<_>>();
    if let Some(input) = &app.shell.row.input {
        return match input.kind {
            Kind::Command => owned(&["⏎ run", "Tab complete", "↑ history", "Esc cancel"]),
            Kind::Search => owned(&["⏎ keep", "Esc clear"]),
        };
    }
    if app.shell.confirm.is_some() {
        return owned(&["y yes", "any other key no"]);
    }
    match &app.shell.popup {
        Some(Popup::Help { .. }) => return owned(&["↑↓ scroll", "Esc close"]),
        Some(Popup::Share(_)) => {
            return owned(&["j/k move", "⏎ choose", "p public/private", "o open", "e export", "Esc close"]);
        }
        Some(Popup::Peek { .. }) => return owned(&["j/k scroll", "Esc close"]),
        None => {}
    }
    if let Some((kind, _)) = crate::vim_editor::cmdline(app) {
        return if kind == ':' {
            owned(&["Tab completes", "⏎ run", "Esc cancel"])
        } else {
            owned(&["⏎ find", "Esc cancel"])
        };
    }
    match top(app) {
        Page::List => match app.list.mode {
            ListMode::Notes => owned(&["/ search", "⏎ open", "A new", "M graph", "Tab hnotes", "? help"]),
            ListMode::Hnotes => owned(&["/ search", "⏎ pages", "Tab notes", "? help"]),
            ListMode::Trash => owned(&["⏎ restore", "dd delete forever", "q back"]),
        },
        Page::Editor => {
            use raven_core::vim::ModeView;
            match crate::vim_editor::mode(app) {
                ModeView::Insert if crate::screens::complete::is_open(app) => {
                    owned(&["[[ completion: ⏎ accept", "Ctrl-N/P"])
                }
                ModeView::Insert | ModeView::Replace => {
                    let mut out = note_fields(app);
                    out.extend(owned(&["Esc normal", "Ctrl-B bold", "Ctrl-K link"]));
                    out
                }
                ModeView::Visual | ModeView::VisualLine | ModeView::VisualBlock => {
                    owned(&["d delete", "y copy", "R refine", "Ctrl-B bold", "Esc normal"])
                }
                _ => {
                    let mut out = note_fields(app);
                    out.extend(owned(&["R refine", "gd follow", "⏎ open", "Q back", "? help"]));
                    out
                }
            }
        }
        Page::Graph => crate::graph::screen::hints(app),
        Page::Hnote(_) => crate::hnotes::pane::hints(app),
        Page::Viewer => crate::attach::viewer::hints(app),
    }
}

/// `items` joined, as many from the front as fit in `room` cells.
fn fitted(items: &[String], room: usize) -> String {
    let mut shown = items.len();
    loop {
        let text = items[..shown].join(GAP);
        if text.width() <= room || shown == 0 {
            return text;
        }
        shown -= 1;
    }
}

fn render_status(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let base = Style::new().fg(theme.muted).bg(theme.bg);
    frame.render_widget(Block::new().style(base), area);
    let buffer = frame.buffer_mut();
    let mut row = area;
    if area.height >= 2 {
        let rule: String = "─".repeat(usize::from(area.width));
        buffer.set_string(area.x, area.y, &rule, base.fg(theme.border));
        row = Rect { y: area.bottom() - 1, height: 1, ..area };
    }
    if row.width < 4 {
        return;
    }
    let width = usize::from(row.width) - 2;
    let left = fit(&status_left(app), width);
    buffer.set_string(row.x + 1, row.y, &left, base.fg(theme.text).add_modifier(Modifier::BOLD));
    let room = width.saturating_sub(left.width() + 4);
    let right = fitted(&hints(app), room);
    if !right.is_empty() {
        let x = row.right() - 1 - right.width() as u16;
        buffer.set_string(x, row.y, &right, base);
    }
}

/// What the command row says when nothing is typed in it: the question, else the newest
/// message, else the notice (a failed save, a settings.toml problem).
pub fn message(app: &App) -> Option<(String, ToastKind)> {
    if let Some(confirm) = &app.shell.confirm {
        return Some((confirm.question(), ToastKind::Info));
    }
    if let Some(toast) = app.shell.toasts.last() {
        return Some((toast.text.clone(), toast.kind));
    }
    // A note another raven-tui is editing says so for as long as it is open here.
    if crate::shell::top(app) == &crate::shell::Page::Editor && crate::notelock::read_only(app) {
        return Some((crate::notelock::READ_ONLY.to_owned(), ToastKind::Error));
    }
    app.notice.as_ref().map(|notice| (notice.clone(), ToastKind::Error))
}

fn render_command(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    frame.render_widget(Block::new().style(base), area);
    if area.width < 4 {
        return;
    }
    let width = usize::from(area.width) - 2;
    // The editor's `:` / `/` line is the vim engine's (v2 V5).
    if let Some((kind, typed)) = crate::vim_editor::cmdline(app) {
        // The cursor can be anywhere in the line (←, →, Option+← / →): what is before it stays
        // in view.
        let at = app.vim.engine.cmdline_cursor().unwrap_or(usize::MAX);
        let before: String = typed.chars().take(at).collect();
        let mut text = format!("{kind}{typed}");
        let mut head = format!("{kind}{before}");
        while head.width() > width.saturating_sub(1) && head.chars().count() > 1 {
            head.remove(0);
            text.remove(0);
        }
        frame.buffer_mut().set_stringn(area.x + 1, area.y, &text, width, base);
        let x = (area.x + 1 + head.width() as u16).min(area.right() - 1);
        frame.set_cursor_position((x, area.y));
        return;
    }
    if let Some(input) = &app.shell.row.input {
        let mut text = format!("{}{}", input.kind.prompt(), input.text);
        // The end of a long line stays in view.
        while text.width() > width.saturating_sub(1) && text.chars().count() > 1 {
            text.remove(0);
        }
        frame.buffer_mut().set_string(area.x + 1, area.y, &text, base);
        let x = (area.x + 1 + text.width() as u16).min(area.right() - 1);
        frame.set_cursor_position((x, area.y));
        return;
    }
    if let Some((text, kind)) = message(app) {
        let colour = match kind {
            ToastKind::Error => theme.danger,
            ToastKind::Success => theme.accent,
            ToastKind::Info => theme.muted,
        };
        let style = if app.shell.confirm.is_some() { base.fg(theme.accent) } else { base.fg(colour) };
        frame.buffer_mut().set_string(area.x + 1, area.y, fit(&text, width), style);
    }
}

fn render_header(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    if area.width < 12 || area.height == 0 {
        return;
    }
    let buffer = frame.buffer_mut();
    buffer.set_string(area.x + 1, area.y, BACK, base.fg(theme.accent));
    let sync = if app.sync.enabled { app.sync.pill(app.now) } else { String::new() };
    let title_x = area.x + 1 + BACK.width() as u16 + 2;
    let sync_room = usize::from(area.width / 3);
    let sync = fit(&sync, sync_room);
    if !sync.is_empty() {
        let style = if app.sync.shown() == raven_net::Status::Error { base.fg(theme.danger) } else { quiet };
        buffer.set_string(area.right() - 1 - sync.width() as u16, area.y, &sync, style);
    }
    let title = app.note.as_ref().map(|open| open.title.as_str()).unwrap_or_default();
    let title = if title.is_empty() { "untitled" } else { title };
    // The editor's note: a lock when private, a globe when public (owner 2026-11-16).
    let title = match (crate::shell::top(app), &app.note) {
        (crate::shell::Page::Editor, Some(open)) => {
            let public = app.notes.iter().any(|note| note.id == open.id && note.is_public);
            format!("{} {title}", crate::share::mark(public))
        }
        _ => title.to_owned(),
    };
    let title = title.as_str();
    let room = usize::from(area.right().saturating_sub(title_x + sync.width() as u16 + 3));
    buffer.set_string(title_x, area.y, fit(title, room), base.add_modifier(Modifier::BOLD));
    if area.height >= 2 {
        let rule: String = "─".repeat(usize::from(area.width));
        buffer.set_string(area.x, area.y + 1, &rule, base.fg(theme.border));
    }
}

/// A click on `‹ notes` goes back; on the sync text, syncs now.
fn header_mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    if event.kind != MouseEventKind::Down(MouseButton::Left) || event.row != area.y {
        return Vec::new();
    }
    let column = event.column.saturating_sub(area.x);
    if (1..1 + BACK.width() as u16).contains(&column) {
        return crate::shell::back(app);
    }
    if app.sync.enabled && event.column >= area.right().saturating_sub(area.width / 3) {
        return app.run_command("sync.now");
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hints_drop_from_the_end_until_they_fit() {
        let items = ["a b", "cc", "ddd"].map(str::to_owned);
        assert_eq!(fitted(&items, 20), "a b  cc  ddd");
        assert_eq!(fitted(&items, 8), "a b  cc");
        assert_eq!(fitted(&items, 2), "");
    }
}
