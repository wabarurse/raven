//! The two search popups: the quick switcher (W11, `QuickSwitcher.svelte`) and the spotlight
//! (S4, `Spotlight.svelte`). Both are a text field over a list; they differ in where the list
//! comes from and in what Enter does.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use unicode_width::UnicodeWidthStr;

use super::{Popup, close_popup, open_popup};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::screens::fit;

/// Both popups show at most this many results (`.slice(0, 50)`).
pub const LIMIT: usize = 50;
pub const SWITCHER_PLACEHOLDER: &str = "find or create a note...";
pub const SPOTLIGHT_PLACEHOLDER: &str = "search notes and handwritten notes...";
pub const NO_MATCHES: &str = "no matches";
const SWITCHER_HINTS: &str = "↑↓ to navigate  ↵ to open  shift ↵ to create  esc to dismiss";
const SPOTLIGHT_HINTS: &str = "↑↓ to navigate  ↵ to open  esc to close";
const MAX_ROWS: u16 = 12;
const WIDTH: u16 = 64;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub title: String,
    /// A handwritten note (the spotlight lists them after the notes, phase 9).
    pub hnote: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Palette {
    pub query: String,
    /// The highlighted result.
    pub active: usize,
    /// The first result shown.
    pub offset: usize,
    pub results: Vec<Entry>,
}

impl Palette {
    fn step(&mut self, by: isize) {
        let last = self.results.len().saturating_sub(1) as isize;
        self.active = (self.active as isize + by).clamp(0, last.max(0)) as usize;
    }
}

fn shown(title: &str) -> String {
    if title.is_empty() { "untitled".to_owned() } else { title.to_owned() }
}

/// The spotlight's results: notes, then handwritten notes, whose label holds the query
/// (`searchableGroups`, then `.slice(0, 50)`).
fn spotlight_results(app: &App, query: &str) -> Vec<Entry> {
    let wanted = query.trim().to_lowercase();
    let notes =
        app.notes.iter().map(|note| Entry { id: note.id.clone(), title: note.title.clone(), hnote: false });
    let hnotes = app.hnotes.listed().iter().map(|h| Entry {
        id: h.id.clone(),
        title: h.label().to_owned(),
        hnote: true,
    });
    notes
        .chain(hnotes)
        .filter(|entry| wanted.is_empty() || entry.title.to_lowercase().contains(&wanted))
        .take(LIMIT)
        .map(|entry| Entry { title: shown(&entry.title), ..entry })
        .collect()
}

/// The handwritten notes arrived: an open spotlight lists them (phase 9).
pub fn hnotes_changed(app: &mut App) {
    let Some(Popup::Spotlight(palette)) = &app.shell.popup else { return };
    let results = spotlight_results(app, &palette.query.clone());
    if let Some(Popup::Spotlight(palette)) = &mut app.shell.popup {
        palette.results = results;
        palette.active = palette.active.min(palette.results.len().saturating_sub(1));
    }
}

pub fn open_switcher(app: &mut App) -> Vec<Command> {
    app.quick_switch.clear();
    open_popup(app, Popup::Switcher(Palette::default()));
    app.ask_quick_switch("")
}

/// ⌥Space / ⌘K: opens the spotlight, or closes it when it is open.
pub fn toggle_spotlight(app: &mut App) -> Vec<Command> {
    if matches!(app.shell.popup, Some(Popup::Spotlight(_))) {
        close_popup(app);
        return Vec::new();
    }
    let results = spotlight_results(app, "");
    open_popup(app, Popup::Spotlight(Palette { results, ..Palette::default() }));
    // The spotlight searches handwritten notes too (phase 9).
    crate::hnotes::ensure_list(app)
}

/// The index thread answered the switcher's question. Says whether the popup changed.
pub fn index_answered(app: &mut App) -> bool {
    let Some(Popup::Switcher(palette)) = &mut app.shell.popup else { return false };
    let Some(answer) = app.quick_switch.answer() else { return false };
    palette.results = answer
        .found
        .iter()
        .take(LIMIT)
        .map(|&at| {
            let note = answer.index.note(at);
            Entry { id: note.id.clone(), title: shown(&note.title), hnote: false }
        })
        .collect();
    palette.active = palette.active.min(palette.results.len().saturating_sub(1));
    true
}

/// The query changed: the list is asked for again.
fn query_changed(app: &mut App) -> Vec<Command> {
    match &mut app.shell.popup {
        Some(Popup::Switcher(palette)) => {
            palette.active = 0;
            palette.offset = 0;
            let query = palette.query.clone();
            app.ask_quick_switch(&query)
        }
        Some(Popup::Spotlight(palette)) => {
            let query = palette.query.clone();
            let results = spotlight_results(app, &query);
            if let Some(Popup::Spotlight(palette)) = &mut app.shell.popup {
                palette.results = results;
                palette.active = palette.active.min(palette.results.len().saturating_sub(1));
                palette.offset = 0;
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}

fn palette_mut(app: &mut App) -> Option<&mut Palette> {
    match &mut app.shell.popup {
        Some(Popup::Switcher(palette) | Popup::Spotlight(palette)) => Some(palette),
        _ => None,
    }
}

pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    let Some(palette) = palette_mut(app) else { return Vec::new() };
    palette.query.extend(text.chars().filter(|c| !c.is_control()));
    query_changed(app)
}

pub fn erase(app: &mut App) -> Vec<Command> {
    let Some(palette) = palette_mut(app) else { return Vec::new() };
    if palette.query.pop().is_none() {
        return Vec::new();
    }
    query_changed(app)
}

pub fn step(app: &mut App, by: isize) {
    if let Some(palette) = palette_mut(app) {
        palette.step(by);
    }
}

/// Enter. In the switcher, `create` (Shift-Enter) or no match makes a note titled as typed.
pub fn accept(app: &mut App, create: bool) -> Vec<Command> {
    let (switcher, palette) = match &app.shell.popup {
        Some(Popup::Switcher(palette)) => (true, palette),
        Some(Popup::Spotlight(palette)) => (false, palette),
        _ => return Vec::new(),
    };
    let chosen = palette.results.get(palette.active).or(palette.results.first());
    let note = chosen.map(|entry| entry.id.clone());
    let hnote = chosen.is_some_and(|entry| entry.hnote);
    let query = palette.query.clone();
    if switcher && (create || note.is_none()) && !query.trim().is_empty() {
        close_popup(app);
        let mut commands = app.flush_draft();
        commands.push(Command::Store(StoreRequest::CreateTitled { title: query }));
        return commands;
    }
    match note {
        // `app.openEntity('hnote', id)`: the handwritten view, with the note's tab.
        Some(id) if hnote => {
            close_popup(app);
            crate::hnotes::open(app, &id)
        }
        Some(id) => {
            close_popup(app);
            app.open_note(&id)
        }
        None => Vec::new(),
    }
}

// --- drawing -------------------------------------------------------------------------------------

/// Where the popup goes, and how many results it shows.
pub fn area(screen: Rect) -> (Rect, u16) {
    let rows = MAX_ROWS.min(screen.height.saturating_sub(8)).max(1);
    let width = WIDTH.min(screen.width.saturating_sub(4)).max(screen.width.min(20));
    let height = (rows + 4).min(screen.height);
    let x = screen.x + (screen.width - width) / 2;
    let y = screen.y + (screen.height.saturating_sub(height) / 4).min(4);
    (Rect { x, y, width, height }, rows)
}

/// The rows of the list inside the popup's area.
pub fn list_area(popup: Rect, rows: u16) -> Rect {
    Rect { x: popup.x + 1, y: popup.y + 2, width: popup.width.saturating_sub(2), height: rows }
}

pub fn render(app: &mut App, frame: &mut Frame, screen: Rect) {
    let theme = app.theme.clone();
    let (popup, rows) = area(screen);
    let (switcher, palette) = match &mut app.shell.popup {
        Some(Popup::Switcher(palette)) => (true, palette),
        Some(Popup::Spotlight(palette)) => (false, palette),
        _ => return,
    };
    if popup.width < 12 || popup.height < 5 {
        return;
    }
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let muted = base.fg(theme.muted);
    frame.render_widget(Clear, popup);
    let title = if switcher { " quick switcher " } else { " spotlight " };
    let block = Block::new()
        .borders(Borders::ALL)
        .border_style(base.fg(theme.muted))
        .title(title)
        .title_style(muted)
        .style(base);
    frame.render_widget(block, popup);
    let inner = usize::from(popup.width - 2);
    let field_y = popup.y + 1;
    // Keep the highlighted row in view.
    let rows_shown = usize::from(rows);
    if palette.active < palette.offset {
        palette.offset = palette.active;
    } else if palette.active >= palette.offset + rows_shown {
        palette.offset = palette.active + 1 - rows_shown;
    }
    let buffer = frame.buffer_mut();
    buffer.set_string(popup.x + 2, field_y, "›", base.fg(theme.accent));
    let field_x = popup.x + 4;
    let field_room = inner.saturating_sub(4);
    let cursor_x = if palette.query.is_empty() {
        let placeholder = if switcher { SWITCHER_PLACEHOLDER } else { SPOTLIGHT_PLACEHOLDER };
        buffer.set_string(field_x, field_y, fit(placeholder, field_room), muted);
        field_x
    } else {
        // The end of a long query stays in view.
        let mut text = palette.query.as_str();
        while text.width() > field_room {
            let mut chars = text.chars();
            chars.next();
            text = chars.as_str();
        }
        buffer.set_string(field_x, field_y, text, base);
        field_x + text.width() as u16
    };
    let list = list_area(popup, rows);
    if palette.results.is_empty() {
        let empty = if !switcher {
            Some((NO_MATCHES.to_owned(), muted))
        } else if !palette.query.trim().is_empty() {
            Some((format!("create “{}”", palette.query), base.bg(theme.hover)))
        } else {
            None
        };
        if let Some((text, style)) = empty {
            buffer.set_style(Rect { height: 1, ..list }, style);
            buffer.set_string(list.x + 1, list.y, fit(&text, inner.saturating_sub(2)), style);
        }
    }
    for (row, entry) in palette.results.iter().enumerate().skip(palette.offset).take(rows_shown) {
        let y = list.y + (row - palette.offset) as u16;
        let style =
            if row == palette.active { base.bg(theme.hover).add_modifier(Modifier::BOLD) } else { base };
        buffer.set_style(Rect { y, height: 1, ..list }, style);
        let kind = match (switcher, entry.hnote) {
            (true, _) => "",
            (false, true) => "handwritten",
            (false, false) => "note",
        };
        let room = inner.saturating_sub(2 + kind.width() + usize::from(!kind.is_empty()));
        buffer.set_string(list.x + 1, y, fit(&entry.title, room), style);
        if !kind.is_empty() {
            let x = list.right() - 1 - kind.width() as u16;
            buffer.set_string(x, y, kind, style.fg(theme.muted).remove_modifier(Modifier::BOLD));
        }
    }
    let hints = if switcher { SWITCHER_HINTS } else { SPOTLIGHT_HINTS };
    buffer.set_string(popup.x + 2, popup.bottom() - 2, fit(hints, inner.saturating_sub(2)), muted);
    frame.set_cursor_position((cursor_x.min(popup.right().saturating_sub(2)), field_y));
}

/// A press inside the popup: a result under the pointer opens.
pub fn click(app: &mut App, screen: Rect, column: u16, row: u16) -> Vec<Command> {
    let (popup, rows) = area(screen);
    let list = list_area(popup, rows);
    let Some(palette) = palette_mut(app) else { return Vec::new() };
    if !list.contains((column, row).into()) {
        return Vec::new();
    }
    let at = palette.offset + usize::from(row - list.y);
    if at < palette.results.len() {
        palette.active = at;
        return accept(app, false);
    }
    // The "create" row stands where the first result would.
    if palette.results.is_empty() && row == list.y { accept(app, false) } else { Vec::new() }
}
