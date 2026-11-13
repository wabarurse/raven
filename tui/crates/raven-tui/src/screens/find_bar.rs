//! The find bar (E11), on the last row of the note pane: the query, `current/total`, previous,
//! next and close — `shared/notesEngine/src/simpleSearchPanel.ts`. While it has the focus its
//! keys are the `Find` rows of the key map and typed text goes into the query.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::Style;
use unicode_width::UnicodeWidthStr;

use super::{FIND, NOTE, ScreenSpec, fit, no_mouse};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: FIND, context: Some(Context::Find), render: no_render, mouse: no_mouse, text };

pub const PLACEHOLDER: &str = "find in note…";
pub const NO_RESULTS: &str = "no results";
const LABEL: &str = " find: ";
/// `‹`, `›` and `✕`, each with a blank either side.
const BUTTONS: &str = " ‹  ›  ✕ ";

/// The bar is part of the note pane, which draws it; as a screen it only holds the focus.
fn no_render(_: &mut App, _: &mut Frame, _: Rect) {}

/// `3/12`, `no results`, or nothing while the query is empty.
pub fn count(app: &App) -> String {
    let Some(open) = &app.note else { return String::new() };
    match (open.editor.find_query(), open.editor.find_status()) {
        (Some(query), Some((current, total))) if !query.is_empty() => {
            if total == 0 {
                NO_RESULTS.to_owned()
            } else {
                format!("{current}/{total}")
            }
        }
        _ => String::new(),
    }
}

pub fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let Some(open) = &app.note else { return };
    let Some(query) = open.editor.find_query() else { return };
    let style = Style::new().fg(theme.text).bg(theme.panel);
    let quiet = style.fg(theme.muted);
    let width = usize::from(area.width);
    let buffer = frame.buffer_mut();
    buffer.set_style(area, style);
    buffer.set_stringn(area.x, area.y, LABEL, width, quiet);
    let count = count(app);
    let right = format!("{count}  {BUTTONS}");
    let right_cells = right.width();
    let field = width.saturating_sub(LABEL.width() + right_cells + 1);
    let field_x = area.x + LABEL.width() as u16;
    if query.is_empty() {
        buffer.set_stringn(field_x, area.y, PLACEHOLDER, field, quiet);
    } else {
        // The end of the query is what is being typed: keep it in view.
        let mut shown: String = query.to_owned();
        while shown.width() > field && !shown.is_empty() {
            shown.remove(0);
        }
        let selected = if open.find_selected { style.bg(theme.selection) } else { style };
        buffer.set_stringn(field_x, area.y, &shown, field, selected);
    }
    if width > right_cells {
        buffer.set_stringn(
            area.x + (width - right_cells) as u16,
            area.y,
            fit(&right, right_cells),
            right_cells,
            quiet,
        );
    }
    if app.focus == FIND {
        let caret = if query.is_empty() { 0 } else { query.width().min(field) };
        frame.set_cursor_position((field_x + caret as u16, area.y));
    }
}

/// A press on the bar: its three buttons, or the field (which takes the focus).
pub fn click(app: &mut App, column: u16, area: Rect) -> Vec<Command> {
    let from_right = area.right().saturating_sub(column);
    match from_right {
        // ` ‹  ›  ✕ `, from the right edge: ✕ in cells 1–3, › in 4–6, ‹ in 7–9.
        1..=3 => app.run_command("find.close"),
        4..=6 => app.run_command("find.next"),
        7..=9 => app.run_command("find.previous"),
        _ => {
            app.set_focus(FIND);
            Vec::new()
        }
    }
}

/// Typed or pasted text goes into the query; a line break cannot be searched for.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    let typed: String = text.chars().filter(|c| !c.is_control()).collect();
    if typed.is_empty() {
        return Vec::new();
    }
    let mut query =
        if open.find_selected { String::new() } else { open.editor.find_query().unwrap_or("").to_owned() };
    query.push_str(&typed);
    open.find_selected = false;
    open.editor.find_set(&query);
    Vec::new()
}

/// Opens the bar (or returns to it) with its text selected, as `openSearchPanel` does.
pub fn open(app: &mut App) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    let query = open.editor.find_query().unwrap_or("").to_owned();
    open.editor.find_set(&query);
    open.find_selected = !query.is_empty();
    app.set_focus(FIND);
    app.sync_viewport();
    Vec::new()
}

pub fn close(app: &mut App) -> Vec<Command> {
    if let Some(open) = app.note.as_mut() {
        open.editor.find_close();
        open.find_selected = false;
    }
    app.set_focus(NOTE);
    app.sync_viewport();
    Vec::new()
}

/// Backspace: the selected text goes as a whole, otherwise the last character.
pub fn erase(app: &mut App) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    let mut query = open.editor.find_query().unwrap_or("").to_owned();
    if open.find_selected {
        query.clear();
    } else {
        query.pop();
    }
    open.find_selected = false;
    open.editor.find_set(&query);
    Vec::new()
}

/// Enter and Shift-Enter: the next or previous match becomes the selection.
pub fn step(app: &mut App, forward: bool) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    open.find_selected = false;
    if forward {
        open.editor.find_next();
    } else {
        open.editor.find_prev();
    }
    Vec::new()
}
