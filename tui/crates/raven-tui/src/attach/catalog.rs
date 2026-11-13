//! The catalog (M4, `AttachmentCatalog.svelte`): the "attachments" section at the bottom of the
//! explorer, above its footer. It starts collapsed and remembers whether it is
//! (`twozero.attachments.collapsed`); its rows are the images, videos and PDFs by name, each
//! marked with its kind. A row opens its file; its actions are behind `m` or a right click.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use raven_core::attachments::Kind;
use serde_json::Value;
use unicode_width::UnicodeWidthStr;

use super::{COLLAPSED_KEY, dialog, kind_of, viewer};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{CATALOG, EXPLORER, NOTE, ScreenSpec, fit, no_mouse, no_text};

/// Drawn by the explorer; a screen of its own for the focus and its keys.
pub const SCREEN: ScreenSpec = ScreenSpec {
    id: CATALOG,
    context: Some(Context::Catalog),
    render: |_, _, _| {},
    mouse: no_mouse,
    text: no_text,
};

pub const TITLE: &str = "attachments";
/// The most file rows shown at once; the rest scroll.
pub const MAX_ROWS: u16 = 6;
/// What the notes above keep when the terminal is short.
const LIST_KEEPS: u16 = 3;

pub struct State {
    pub collapsed: bool,
    pub selected: usize,
    pub offset: usize,
}

impl Default for State {
    fn default() -> Self {
        Self { collapsed: true, selected: 0, offset: 0 }
    }
}

/// The mark of a kind (the desktop's three icons).
pub const fn mark(kind: Kind) -> &'static str {
    match kind {
        Kind::Image => "▣",
        Kind::Pdf => "▤",
        Kind::Video => "▶",
    }
}

fn count(app: &App) -> usize {
    app.attach.listed_files("").len()
}

/// How many rows the section takes in an explorer `width` cells wide.
pub fn rows(app: &App, width: u16) -> u16 {
    // Without a single attachment the section is not shown: a terminal has no row to spare
    // for an empty heading (the desktop shows it with a hint underneath).
    let files = count(app) as u16;
    if width == 0 || files == 0 {
        0
    } else if app.attach.catalog.collapsed {
        1
    } else {
        1 + files.min(MAX_ROWS)
    }
}

/// The section's place: right above the footer, never over the header or the last notes.
pub fn area(app: &App, explorer: Rect, foot: Rect, header_rows: u16) -> Rect {
    let room = foot.y.saturating_sub(explorer.y + header_rows);
    let wanted = rows(app, explorer.width);
    let height = if room > LIST_KEEPS { wanted.min(room - LIST_KEEPS) } else { 0 };
    Rect { y: foot.y - height, height, ..explorer }
}

/// Keeps the selection on a row that exists and in view.
pub fn clamp(app: &mut App) {
    let count = count(app);
    let catalog = &mut app.attach.catalog;
    catalog.selected = catalog.selected.min(count.saturating_sub(1));
    let shown = usize::from(MAX_ROWS);
    if catalog.selected < catalog.offset {
        catalog.offset = catalog.selected;
    } else if catalog.selected >= catalog.offset + shown {
        catalog.offset = catalog.selected + 1 - shown;
    }
    catalog.offset = catalog.offset.min(count.saturating_sub(shown));
}

pub fn render(app: &App, frame: &mut Frame, area: Rect) {
    if area.height == 0 || area.width < 6 {
        return;
    }
    let theme = &app.theme;
    let panel = Style::new().fg(theme.text).bg(theme.panel);
    let quiet = panel.fg(theme.muted);
    let focused = app.focus == CATALOG;
    let catalog = &app.attach.catalog;
    let files = app.attach.listed_files("");
    let width = usize::from(area.width);
    let buffer = frame.buffer_mut();
    buffer.set_style(area, panel);
    // `▸ attachments  2`, as the desktop's chevron, name and count.
    let chevron = if catalog.collapsed { "▸" } else { "▾" };
    let head = if focused && (catalog.collapsed || files.is_empty()) {
        quiet.bg(theme.selection).add_modifier(Modifier::BOLD)
    } else {
        quiet.add_modifier(Modifier::BOLD)
    };
    buffer.set_style(Rect { height: 1, ..area }, head);
    buffer.set_stringn(area.x + 1, area.y, format!("{chevron} {TITLE}"), width.saturating_sub(2), head);
    let total = files.len().to_string();
    if width > TITLE.len() + total.len() + 6 {
        buffer.set_stringn(area.right() - 1 - total.len() as u16, area.y, &total, total.len(), head);
    }
    if catalog.collapsed || area.height < 2 {
        return;
    }
    if files.is_empty() {
        buffer.set_stringn(area.x + 1, area.y + 1, fit(dialog::NOTHING_YET, width - 2), width - 2, quiet);
        return;
    }
    for (index, file) in files.iter().enumerate().skip(catalog.offset).take(usize::from(area.height) - 1) {
        let y = area.y + 1 + (index - catalog.offset) as u16;
        let kind = kind_of(file);
        let lit = focused && index == catalog.selected;
        let style = if lit { panel.bg(theme.selection) } else { panel };
        buffer.set_style(Rect { y, height: 1, ..area }, style);
        buffer.set_stringn(area.x + 1, y, mark(kind), 1, if lit { style } else { quiet });
        let word = kind.name();
        let room = width.saturating_sub(4 + word.width() + 2);
        buffer.set_stringn(area.x + 3, y, fit(&file.name, room), room, style);
        if width > word.width() + 8 {
            let x = area.right() - 1 - word.width() as u16;
            buffer.set_stringn(x, y, word, word.width(), if lit { style } else { quiet });
        }
    }
}

/// The header collapses and expands the section, kept as the desktop keeps it.
pub fn toggle(app: &mut App) -> Vec<Command> {
    let collapsed = !app.attach.catalog.collapsed;
    app.attach.catalog.collapsed = collapsed;
    if collapsed && app.focus == CATALOG {
        leave(app);
    }
    vec![Command::SaveSetting { key: COLLAPSED_KEY, value: Value::from(collapsed.to_string()) }]
}

/// `a` in the explorer: the keyboard goes to the section, which opens if it was collapsed.
pub fn focus(app: &mut App) -> Vec<Command> {
    if app.layout().explorer.is_none() {
        return Vec::new();
    }
    let commands = if app.attach.catalog.collapsed { toggle(app) } else { Vec::new() };
    app.focus = CATALOG;
    clamp(app);
    commands
}

pub fn leave(app: &mut App) -> Vec<Command> {
    if app.focus == CATALOG {
        app.focus = EXPLORER;
        if app.layout().explorer.is_none() {
            app.set_focus(NOTE);
        }
    }
    Vec::new()
}

pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    let catalog = &mut app.attach.catalog;
    catalog.selected = catalog.selected.saturating_add_signed(by);
    clamp(app);
    Vec::new()
}

fn selected_id(app: &App) -> Option<String> {
    app.attach.listed_files("").get(app.attach.catalog.selected).map(|file| file.id.clone())
}

/// Enter, a click: "open attachment".
pub fn open(app: &mut App) -> Vec<Command> {
    match selected_id(app) {
        Some(id) => viewer::open_file(app, &id),
        None => Vec::new(),
    }
}

/// `m`, a right click: the row's actions.
pub fn actions(app: &mut App) -> Vec<Command> {
    match selected_id(app) {
        Some(id) => dialog::actions(app, &id),
        None => Vec::new(),
    }
}

pub fn rename(app: &mut App) -> Vec<Command> {
    match selected_id(app) {
        Some(id) => dialog::rename(app, &id),
        None => Vec::new(),
    }
}

pub fn save(app: &mut App) -> Vec<Command> {
    match selected_id(app) {
        Some(id) => dialog::save_file(app, &id),
        None => Vec::new(),
    }
}

/// A pointer event inside the section.
pub fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    let total = count(app);
    let row = (at.y > area.y).then(|| app.attach.catalog.offset + usize::from(at.y - area.y - 1));
    match event.kind {
        MouseEventKind::ScrollDown => {
            let last = total.saturating_sub(usize::from(MAX_ROWS));
            app.attach.catalog.offset = (app.attach.catalog.offset + 1).min(last);
        }
        MouseEventKind::ScrollUp => app.attach.catalog.offset = app.attach.catalog.offset.saturating_sub(1),
        MouseEventKind::Down(MouseButton::Left) if at.y == area.y => return toggle(app),
        MouseEventKind::Down(button @ (MouseButton::Left | MouseButton::Right)) => {
            if let Some(row) = row.filter(|row| *row < total) {
                app.focus = CATALOG;
                app.attach.catalog.selected = row;
                return if button == MouseButton::Left { open(app) } else { actions(app) };
            }
        }
        _ => {}
    }
    Vec::new()
}
