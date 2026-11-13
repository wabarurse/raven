//! The dialogs of attachments: the path prompt of "attach files…" (M1, the desktop's file
//! dialog), "save as" (M10, its save dialog), "rename attachment" (M4), the reuse picker (M3),
//! the actions of a catalog row, and the field of "find in pdf" (drawn by the viewer).
//!
//! One dialog is open at a time and it has the keyboard: a screen of its own for the focus and
//! its keys (`Context::Dialog`), drawn over whatever is underneath.

use std::sync::Arc;

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use unicode_width::UnicodeWidthStr;

use super::worker::{FilesRequest, clean_path};
use super::{kind_of, viewer};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{ATTACH_DIALOG, ATTACH_VIEWER, EXPLORER, ScreenSpec, fit, no_mouse};

pub const SCREEN: ScreenSpec = ScreenSpec {
    id: ATTACH_DIALOG,
    context: Some(Context::Dialog),
    render: |_, _, _| {},
    mouse: no_mouse,
    text: type_text,
};

pub const ATTACH_TITLE: &str = "attach files";
pub const SAVE_TITLE: &str = "save as";
pub const RENAME_TITLE: &str = "rename attachment";
pub const REUSE_TITLE: &str = "reuse attachment";
pub const SEARCH_PLACEHOLDER: &str = "search attachments…";
pub const NO_MATCH: &str = "no matching attachments";
/// `AttachmentCatalog.svelte`: the empty list.
pub const NOTHING_YET: &str = "photos, videos and pdfs you import appear here.";
pub const EXISTS: &str = "a file is already there — enter replaces it";
/// What a catalog row's "…" offers. The desktop has "rename" and "save original"; opening is a
/// click on the row there, and deleting is the data layer's `deleteFile`.
pub const ACTIONS: [&str; 4] = ["open", "rename", "save original", "delete"];
/// The most rows of a list shown at once.
const LIST_ROWS: usize = 8;
const WIDTH: u16 = 64;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Dialog {
    Attach {
        note: String,
        path: String,
        hints: Vec<String>,
    },
    Save {
        src: Arc<str>,
        name: String,
        path: String,
        exists: bool,
        hints: Vec<String>,
    },
    Rename {
        id: String,
        name: String,
        error: Option<String>,
    },
    Picker {
        note: String,
        query: String,
        selected: usize,
    },
    Actions {
        id: String,
        name: String,
        selected: usize,
    },
    /// "find in pdf": the field is the viewer's bottom row.
    Find {
        query: String,
    },
}

impl Dialog {
    pub fn title(&self) -> &str {
        match self {
            Self::Attach { .. } => ATTACH_TITLE,
            Self::Save { .. } => SAVE_TITLE,
            Self::Rename { .. } => RENAME_TITLE,
            Self::Picker { .. } => REUSE_TITLE,
            Self::Actions { name, .. } => name,
            Self::Find { .. } => "find in pdf",
        }
    }

    /// The text being typed, if the dialog has a field.
    pub fn field(&self) -> Option<&str> {
        match self {
            Self::Attach { path, .. } | Self::Save { path, .. } => Some(path),
            Self::Rename { name, .. } => Some(name),
            Self::Picker { query, .. } | Self::Find { query } => Some(query),
            Self::Actions { .. } => None,
        }
    }

    fn field_mut(&mut self) -> Option<&mut String> {
        match self {
            Self::Attach { path, .. } | Self::Save { path, .. } => Some(path),
            Self::Rename { name, .. } => Some(name),
            Self::Picker { query, .. } | Self::Find { query } => Some(query),
            Self::Actions { .. } => None,
        }
    }

    fn hint(&self) -> &'static str {
        match self {
            Self::Attach { .. } => "enter attach · tab complete · esc cancel",
            Self::Save { .. } => "enter save · tab complete · esc cancel",
            Self::Rename { .. } => "enter save · esc cancel",
            Self::Picker { .. } => "enter insert · esc cancel",
            Self::Actions { .. } => "enter choose · esc cancel",
            Self::Find { .. } => "enter next · esc close",
        }
    }
}

pub fn open(app: &mut App, dialog: Dialog) {
    if app.focus != ATTACH_DIALOG {
        app.attach.dialog_return = app.focus;
    }
    app.attach.dialog = Some(dialog);
    // Not `set_focus`: the viewer underneath stays open.
    app.focus = ATTACH_DIALOG;
}

pub fn close(app: &mut App) {
    if app.attach.dialog.take().is_none() {
        return;
    }
    let back = app.attach.dialog_return;
    if back == ATTACH_VIEWER && app.full_screen == Some(ATTACH_VIEWER) {
        app.focus = back;
    } else {
        app.focus = EXPLORER;
        app.set_focus(back);
        if app.focus == EXPLORER && app.layout().explorer.is_none() {
            app.set_focus(crate::screens::NOTE);
        }
    }
}

/// The rows of the dialog's list: `(label, note at the right)`.
fn list(app: &App, dialog: &Dialog) -> Vec<(String, String)> {
    match dialog {
        Dialog::Picker { query, .. } => app
            .attach
            .listed_files(query)
            .into_iter()
            .map(|file| (file.name.clone(), kind_of(file).name().to_owned()))
            .collect(),
        Dialog::Actions { .. } => {
            ACTIONS.iter().map(|action| ((*action).to_owned(), String::new())).collect()
        }
        Dialog::Attach { hints, .. } | Dialog::Save { hints, .. } => {
            hints.iter().map(|hint| (hint.clone(), String::new())).collect()
        }
        Dialog::Rename { .. } | Dialog::Find { .. } => Vec::new(),
    }
}

fn selected(dialog: &Dialog) -> Option<usize> {
    match dialog {
        Dialog::Picker { selected, .. } | Dialog::Actions { selected, .. } => Some(*selected),
        _ => None,
    }
}

/// The line under the field: an error, a warning, or what an empty list says.
fn message(app: &App, dialog: &Dialog) -> Option<(String, bool)> {
    match dialog {
        Dialog::Rename { error: Some(error), .. } => Some((error.clone(), true)),
        Dialog::Save { exists: true, .. } => Some((EXISTS.to_owned(), true)),
        Dialog::Picker { query, .. } if app.attach.listed_files(query).is_empty() => {
            Some(((if query.is_empty() { NOTHING_YET } else { NO_MATCH }).to_owned(), false))
        }
        _ => None,
    }
}

/// Where the dialog is: its box, its list's first row and rows, and the list's first item.
struct Geometry {
    frame: Rect,
    list: Rect,
    offset: usize,
}

fn geometry(app: &App, dialog: &Dialog, screen: Rect) -> Option<Geometry> {
    if matches!(dialog, Dialog::Find { .. }) || screen.width < 12 || screen.height < 5 {
        return None;
    }
    let items = list(app, dialog).len();
    let rows = items.min(LIST_ROWS);
    let field = u16::from(dialog.field().is_some());
    let extra = u16::from(message(app, dialog).is_some());
    let height = (2 + field + extra + rows as u16 + 1).min(screen.height);
    let width = WIDTH.min(screen.width.saturating_sub(4)).max(12.min(screen.width));
    let frame = Rect {
        x: screen.x + (screen.width - width) / 2,
        y: screen.y + (screen.height - height) / 3,
        width,
        height,
    };
    let offset = selected(dialog).map_or(0, |at| at.saturating_sub(rows.saturating_sub(1)));
    let list = Rect {
        x: frame.x + 1,
        y: frame.y + 1 + field + extra,
        width: width - 2,
        height: (rows as u16).min(height.saturating_sub(3 + field + extra)),
    };
    Some(Geometry { frame, list, offset })
}

pub fn render(app: &mut App, frame: &mut Frame, screen: Rect) {
    let Some(dialog) = app.attach.dialog.clone() else { return };
    let Some(Geometry { frame: area, list: list_area, offset }) = geometry(app, &dialog, screen) else {
        return;
    };
    let theme = &app.theme;
    let panel = Style::new().fg(theme.text).bg(theme.panel);
    let quiet = panel.fg(theme.muted);
    frame.render_widget(Clear, area);
    let title = format!(" {} ", fit(dialog.title(), usize::from(area.width.saturating_sub(4))));
    let block =
        Block::new().borders(Borders::ALL).border_style(quiet.fg(theme.border)).style(panel).title(title);
    frame.render_widget(block, area);
    let inner = Rect { x: area.x + 1, y: area.y + 1, width: area.width - 2, height: area.height - 2 };
    let width = usize::from(inner.width);
    let mut y = inner.y;
    if let Some(field) = dialog.field() {
        let buffer = frame.buffer_mut();
        buffer.set_stringn(inner.x, y, "> ", width, quiet);
        let room = width.saturating_sub(3);
        if field.is_empty() && matches!(dialog, Dialog::Picker { .. }) {
            buffer.set_stringn(inner.x + 2, y, SEARCH_PLACEHOLDER, room, quiet);
        }
        // The end of a long path stays in view.
        let mut shown = field;
        while shown.width() > room {
            let mut chars = shown.chars();
            chars.next();
            shown = chars.as_str();
        }
        buffer.set_stringn(inner.x + 2, y, shown, room, panel);
        frame.set_cursor_position((inner.x + 2 + shown.width() as u16, y));
        y += 1;
    }
    let buffer = frame.buffer_mut();
    if let Some((text, alarm)) = message(app, &dialog) {
        let style = if alarm { panel.fg(theme.danger) } else { quiet };
        buffer.set_stringn(inner.x, y, fit(&text, width), width, style);
    }
    let chosen = selected(&dialog);
    for (row, (label, note)) in
        list(app, &dialog).iter().enumerate().skip(offset).take(usize::from(list_area.height))
    {
        let y = list_area.y + (row - offset) as u16;
        let lit = chosen == Some(row);
        let style = if lit { panel.bg(theme.selection).add_modifier(Modifier::BOLD) } else { panel };
        buffer.set_style(Rect { y, height: 1, ..list_area }, style);
        buffer.set_stringn(list_area.x, y, if lit { "▸ " } else { "  " }, width, style);
        let room = width.saturating_sub(3 + note.width() + 1);
        buffer.set_stringn(list_area.x + 2, y, fit(label, room), room, style);
        if !note.is_empty() && width > note.width() + 4 {
            let x = list_area.right() - 1 - note.width() as u16;
            buffer.set_stringn(x, y, note, note.width(), if lit { style } else { quiet });
        }
    }
    let last = area.bottom() - 2;
    if last > inner.y || dialog.field().is_none() {
        buffer.set_stringn(inner.x, last, fit(dialog.hint(), width), width, quiet);
    }
}

/// A dialog is modal: every press is its own. On a row it chooses the row; outside the box it
/// closes the dialog.
pub fn mouse(app: &mut App, event: MouseEvent) -> Option<Vec<Command>> {
    let dialog = app.attach.dialog.clone()?;
    let screen = Rect::new(0, 0, app.size.0, app.size.1);
    let at = Position::new(event.column, event.row);
    match event.kind {
        MouseEventKind::ScrollDown => return Some(step(app, 1)),
        MouseEventKind::ScrollUp => return Some(step(app, -1)),
        MouseEventKind::Down(MouseButton::Left) => {}
        _ => return Some(Vec::new()),
    }
    let Some(Geometry { frame, list: list_area, offset }) = geometry(app, &dialog, screen) else {
        return Some(Vec::new());
    };
    if !frame.contains(at) {
        return Some(cancel(app));
    }
    if list_area.contains(at) && selected(&dialog).is_some() {
        let row = offset + usize::from(at.y - list_area.y);
        if let Some(Dialog::Picker { selected, .. } | Dialog::Actions { selected, .. }) =
            &mut app.attach.dialog
        {
            *selected = row;
        }
        return Some(accept(app));
    }
    Some(Vec::new())
}

fn remember_dir(path: &str) -> Option<String> {
    path.rfind('/').map(|slash| path[..=slash].to_owned())
}

/// Enter.
pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(dialog) = app.attach.dialog.clone() else { return Vec::new() };
    match dialog {
        Dialog::Attach { note, path, .. } => {
            let path = path.trim().to_owned();
            if path.is_empty() || path.ends_with('/') {
                return Vec::new();
            }
            if let Some(dir) = remember_dir(&path) {
                app.attach.attach_dir = dir;
            }
            close(app);
            let base = app.sync.server.clone();
            vec![Command::Files(FilesRequest::Attach { note, paths: vec![path], base, pasted: None })]
        }
        Dialog::Save { src, name, path, exists, .. } => {
            let path = path.trim().to_owned();
            if path.is_empty() {
                return Vec::new();
            }
            if let Some(dir) = remember_dir(&path) {
                app.attach.save_dir = dir.trim_end_matches('/').to_owned();
            }
            app.attach.last_save = Some((src.clone(), name.clone()));
            close(app);
            vec![Command::Files(FilesRequest::Save { src, name, path, replace: exists })]
        }
        // Stays open until the store has answered: an error is shown in it.
        Dialog::Rename { id, name, .. } => vec![Command::Files(FilesRequest::Rename { id, name })],
        Dialog::Picker { note, query, selected } => {
            let Some(id) = app.attach.listed_files(&query).get(selected).map(|file| file.id.clone()) else {
                return Vec::new();
            };
            close(app);
            super::insert_file(app, &note, &id)
        }
        Dialog::Actions { id, selected, .. } => {
            close(app);
            match ACTIONS.get(selected).copied() {
                Some("open") => viewer::open_file(app, &id),
                Some("rename") => rename(app, &id),
                Some("save original") => save_file(app, &id),
                Some("delete") => vec![Command::Files(FilesRequest::Delete { id })],
                _ => Vec::new(),
            }
        }
        Dialog::Find { .. } => viewer::find_next(app),
    }
}

/// Esc.
pub fn cancel(app: &mut App) -> Vec<Command> {
    if matches!(app.attach.dialog, Some(Dialog::Find { .. })) {
        viewer::close_find(app);
    }
    close(app);
    Vec::new()
}

/// ↑ and ↓.
pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    let Some(dialog) = app.attach.dialog.clone() else { return Vec::new() };
    let count = list(app, &dialog).len();
    if let Some(Dialog::Picker { selected, .. } | Dialog::Actions { selected, .. }) = &mut app.attach.dialog
        && count > 0
    {
        *selected = selected.saturating_add_signed(by).min(count - 1);
    }
    Vec::new()
}

fn field_changed(app: &mut App) {
    match &mut app.attach.dialog {
        Some(Dialog::Picker { selected, .. }) => *selected = 0,
        Some(Dialog::Attach { hints, .. }) => hints.clear(),
        Some(Dialog::Save { hints, exists, .. }) => {
            hints.clear();
            *exists = false;
        }
        Some(Dialog::Rename { error, .. }) => *error = None,
        Some(Dialog::Find { query }) => {
            let query = query.clone();
            viewer::set_query(app, &query);
        }
        _ => {}
    }
}

/// Backspace.
pub fn erase(app: &mut App) -> Vec<Command> {
    if let Some(field) = app.attach.dialog.as_mut().and_then(Dialog::field_mut) {
        field.pop();
        field_changed(app);
    }
    Vec::new()
}

/// Typed or pasted text goes into the field. A pasted path replaces what a path field holds.
pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    let typed: String = text.chars().filter(|c| !c.is_control()).collect();
    let Some(dialog) = &mut app.attach.dialog else { return Vec::new() };
    let path_field = matches!(dialog, Dialog::Attach { .. } | Dialog::Save { .. });
    let Some(field) = dialog.field_mut() else { return Vec::new() };
    if typed.is_empty() {
        return Vec::new();
    }
    let pasted = clean_path(&typed);
    let rooted = |path: &str| path.starts_with('/') || path.starts_with('~');
    if path_field && typed.chars().count() > 1 && rooted(&pasted) {
        *field = pasted;
    } else if path_field && field.ends_with('/') && rooted(&typed) {
        // A path from the root or the home folder replaces the folder that was offered.
        *field = typed;
    } else {
        field.push_str(&typed);
    }
    field_changed(app);
    Vec::new()
}

/// Tab in a path field.
pub fn complete(app: &mut App) -> Vec<Command> {
    match &app.attach.dialog {
        Some(Dialog::Attach { path, .. } | Dialog::Save { path, .. }) => {
            vec![Command::Files(FilesRequest::Complete { typed: path.clone() })]
        }
        _ => Vec::new(),
    }
}

/// The files thread's answer to Tab, if the field still holds what was asked about.
pub fn completed(app: &mut App, typed: &str, completed: String, candidates: Vec<String>) {
    if let Some(Dialog::Attach { path, hints, .. } | Dialog::Save { path, hints, .. }) =
        &mut app.attach.dialog
        && path == typed
    {
        *path = completed;
        *hints = if candidates.len() > 1 { candidates } else { Vec::new() };
    }
}

pub fn rename(app: &mut App, id: &str) -> Vec<Command> {
    if let Some(file) = app.attach.file(id) {
        let dialog = Dialog::Rename { id: file.id.clone(), name: file.name.clone(), error: None };
        open(app, dialog);
    }
    Vec::new()
}

/// "save as" for a source: the path prompt, offered in the folder last saved to.
pub fn save(app: &mut App, src: Arc<str>, name: &str) -> Vec<Command> {
    let dir = app.attach.save_dir.trim_end_matches('/');
    let path = if dir.is_empty() { format!("/{name}") } else { format!("{dir}/{name}") };
    open(app, Dialog::Save { src, name: name.to_owned(), path, exists: false, hints: Vec::new() });
    Vec::new()
}

/// "save original" of a file row.
pub fn save_file(app: &mut App, id: &str) -> Vec<Command> {
    let Some(name) = app.attach.file(id).map(|file| file.name.clone()) else { return Vec::new() };
    save(app, format!("file:{id}").into(), &name)
}

pub fn actions(app: &mut App, id: &str) -> Vec<Command> {
    if let Some(file) = app.attach.file(id) {
        let dialog = Dialog::Actions { id: file.id.clone(), name: file.name.clone(), selected: 0 };
        open(app, dialog);
    }
    Vec::new()
}

/// A file is already at the path: ask again, where Enter on the same path replaces it.
pub fn ask_replace(app: &mut App, typed: &str) {
    let Some((src, name)) = app.attach.last_save.clone() else { return };
    open(app, Dialog::Save { src, name, path: typed.to_owned(), exists: true, hints: Vec::new() });
}
