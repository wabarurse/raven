//! Authored links (`/api/links`) and the link picker (H3) — `LinkPicker.svelte`.
//!
//! "link…" on a handwritten note opens the picker: the links the note already has, each with
//! its remove button, then every note and handwritten note that is not linked yet and holds the
//! query, the most linked first. Enter (or a click) on a suggestion links it and clears the
//! query, as on the desktop; Enter or a click on a linked row's `×` removes that link. Links
//! are server data: they are asked for when the picker opens and again after each change.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use raven_core::graph::{EntityLink, EntityRef, compare_by_degree, entity_degrees};
use raven_net::remote::{Link, LinkBody};
use unicode_width::UnicodeWidthStr;

use crate::app::App;
use crate::event::Command;
use crate::remote_worker::{RemoteEvent, RemoteRequest};
use crate::screens::fit;
use crate::shell::{self, Popup, toast};

pub const PLACEHOLDER: &str = "search notes and handwritten notes...";
pub const LINKED: &str = "linked";
pub const ADD: &str = "add a link";
pub const NO_MATCHES: &str = "no matches";
pub const HINTS: &str = "↵ or click to link  esc to close";
pub const REMOVE_MARK: &str = "×";
const MAX_ROWS: u16 = 12;
const WIDTH: u16 = 64;

#[derive(Debug, Default)]
pub struct State {
    /// Every link, for the picker's order and the graph (`useLinks`).
    pub all: Option<Vec<Link>>,
    /// The links of the entity the picker is open on (`useLinksForEntity`).
    pub of_entity: Option<((String, String), Vec<Link>)>,
    /// The note list the last update saw (its address), to tell when a new one arrived.
    pub seen_notes: usize,
    /// The file rows the last update saw (their address): the graph is built again on a change.
    pub seen_files: usize,
    /// `GET /api/links` is on its way; when its last answer came.
    all_loading: bool,
    all_at: Option<u64>,
    pub all_error: bool,
}

/// How long a list of links is taken as current (the handwritten list's `staleTime`).
const STALE_MS: u64 = 30_000;

/// Asks for every link when there is no list yet or it is stale (the graph's "everything").
pub fn ensure_all(app: &mut App) -> Vec<Command> {
    let state = &app.links;
    let fresh = state.all_at.is_some_and(|at| app.now.saturating_sub(at) < STALE_MS);
    if state.all_loading || fresh || state.all_error {
        return Vec::new();
    }
    app.links.all_loading = true;
    vec![Command::Remote(RemoteRequest::Links)]
}

/// The open picker.
#[derive(Clone, Debug, Default)]
pub struct Picker {
    pub kind: String,
    pub id: String,
    pub query: String,
    /// The highlighted row: linked rows first, then suggestions.
    pub active: usize,
    pub offset: usize,
    /// The arrows moved the highlight. Until they do it stays on the first suggestion, so Enter
    /// after typing links what was typed and never removes a link.
    pub moved: bool,
}

/// One row of the picker.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    /// A link the entity has: the link's id and the other end's label.
    Linked { link: String, label: String },
    /// Something to link: its type, id and label.
    Suggestion { kind: String, id: String, label: String },
}

/// `searchableGroups`: notes, then handwritten notes, each with its label.
pub fn searchable(app: &App) -> Vec<(&'static str, String, String)> {
    let mut out: Vec<(&'static str, String, String)> =
        app.notes.iter().map(|note| ("note", note.id.clone(), note.title.clone())).collect();
    out.extend(app.hnotes.listed().iter().map(|h| ("hnote", h.id.clone(), h.label().to_owned())));
    out
}

/// `labelFor`.
pub fn label_for(searchable: &[(&'static str, String, String)], kind: &str, id: &str) -> String {
    searchable
        .iter()
        .find(|(k, i, _)| *k == kind && i == id)
        .map(|(_, _, label)| label.clone())
        .unwrap_or_else(|| format!("{kind} ({})", id.chars().take(8).collect::<String>()))
}

fn entity_links(links: &[Link]) -> Vec<EntityLink> {
    links
        .iter()
        .map(|link| EntityLink {
            entity_a_type: link.entity_a_type.clone(),
            entity_a_id: link.entity_a_id.clone(),
            entity_b_type: link.entity_b_type.clone(),
            entity_b_id: link.entity_b_id.clone(),
        })
        .collect()
}

/// The picker's rows, in order.
pub fn rows(app: &App, picker: &Picker) -> Vec<Row> {
    let searchable = searchable(app);
    let existing: &[Link] = match &app.links.of_entity {
        Some(((kind, id), links)) if *kind == picker.kind && *id == picker.id => links,
        _ => &[],
    };
    let mut rows: Vec<Row> = existing
        .iter()
        .map(|link| {
            let (kind, id) = link.other(&picker.id);
            Row::Linked { link: link.id.clone(), label: label_for(&searchable, kind, id) }
        })
        .collect();
    let linked: std::collections::HashSet<(String, String)> = existing
        .iter()
        .map(|link| {
            let (kind, id) = link.other(&picker.id);
            (kind.to_owned(), id.to_owned())
        })
        .collect();
    let degrees = entity_degrees(&entity_links(app.links.all.as_deref().unwrap_or_default()));
    let query = picker.query.to_lowercase();
    let mut found: Vec<(&'static str, String, String)> = searchable
        .into_iter()
        .filter(|(kind, id, _)| !(id == &picker.id && *kind == picker.kind))
        .filter(|(kind, id, _)| !linked.contains(&((*kind).to_owned(), id.clone())))
        .filter(|(_, _, label)| label.to_lowercase().contains(&query))
        .collect();
    found.sort_by(|a, b| {
        let a = EntityRef { kind: a.0.to_owned(), id: a.1.clone() };
        let b = EntityRef { kind: b.0.to_owned(), id: b.1.clone() };
        compare_by_degree(&degrees, &a, &b)
    });
    rows.extend(found.into_iter().map(|(kind, id, label)| Row::Suggestion {
        kind: kind.to_owned(),
        id,
        label,
    }));
    rows
}

/// The end of every update: the highlighted row stays on a row that exists, and on the first
/// suggestion until the arrows move it.
pub fn after_update(app: &mut App) {
    let Some(open) = picker(app).cloned() else { return };
    let rows = rows(app, &open);
    let first = rows.iter().position(|row| matches!(row, Row::Suggestion { .. })).unwrap_or(0);
    if let Some(picker) = picker_mut(app) {
        if !picker.moved {
            picker.active = first;
        }
        picker.active = picker.active.min(rows.len().saturating_sub(1));
    }
}

/// "link…": opens the picker on an entity and asks for its links.
pub fn open(app: &mut App, kind: &str, id: &str) -> Vec<Command> {
    let picker = Picker { kind: kind.to_owned(), id: id.to_owned(), ..Picker::default() };
    shell::open_popup(app, Popup::LinkPicker(picker));
    let mut commands = refetch(kind, id);
    // The suggestions name handwritten notes too.
    commands.extend(crate::hnotes::ensure_list(app));
    commands
}

fn refetch(kind: &str, id: &str) -> Vec<Command> {
    vec![
        Command::Remote(RemoteRequest::LinksFor { kind: kind.to_owned(), id: id.to_owned() }),
        Command::Remote(RemoteRequest::Links),
    ]
}

fn picker_mut(app: &mut App) -> Option<&mut Picker> {
    match &mut app.shell.popup {
        Some(Popup::LinkPicker(picker)) => Some(picker),
        _ => None,
    }
}

fn picker(app: &App) -> Option<&Picker> {
    match &app.shell.popup {
        Some(Popup::LinkPicker(picker)) => Some(picker),
        _ => None,
    }
}

pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    if let Some(picker) = picker_mut(app) {
        picker.query.extend(text.chars().filter(|c| !c.is_control()));
        picker.moved = false;
        picker.offset = 0;
    }
    Vec::new()
}

pub fn erase(app: &mut App) -> Vec<Command> {
    if let Some(picker) = picker_mut(app) {
        picker.query.pop();
        picker.moved = false;
        picker.offset = 0;
    }
    Vec::new()
}

pub fn step(app: &mut App, by: isize) {
    let Some(open) = picker(app).cloned() else { return };
    let count = rows(app, &open).len();
    if let Some(picker) = picker_mut(app) {
        let last = count.saturating_sub(1) as isize;
        picker.active = (picker.active as isize + by).clamp(0, last.max(0)) as usize;
        picker.moved = true;
    }
}

/// Enter (or a click) on a row.
fn choose(app: &mut App, row: Row) -> Vec<Command> {
    let Some(open) = picker(app).cloned() else { return Vec::new() };
    match row {
        Row::Linked { link, .. } => vec![Command::Remote(RemoteRequest::DeleteLink { id: link })],
        Row::Suggestion { kind, id, .. } => {
            if let Some(picker) = picker_mut(app) {
                picker.query.clear();
                picker.moved = false;
                picker.offset = 0;
            }
            vec![Command::Remote(RemoteRequest::CreateLink(LinkBody {
                entity_a_type: open.kind,
                entity_a_id: open.id,
                entity_b_type: kind,
                entity_b_id: id,
            }))]
        }
    }
}

pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(open) = picker(app).cloned() else { return Vec::new() };
    match rows(app, &open).into_iter().nth(open.active) {
        Some(row) => choose(app, row),
        None => Vec::new(),
    }
}

/// An answer about links. `None` when it is not one.
pub fn on_event(app: &mut App, event: &RemoteEvent) -> Option<Vec<Command>> {
    match event {
        RemoteEvent::Links(answer) => {
            app.links.all_loading = false;
            app.links.all_at = Some(app.now);
            app.links.all_error = answer.is_err();
            if let Ok(links) = answer {
                app.links.all = Some(links.clone());
                crate::graph::links_changed(app);
            }
            Some(Vec::new())
        }
        RemoteEvent::LinksFor { kind, id, answer } => {
            if let Ok(links) = answer {
                app.links.of_entity = Some(((kind.clone(), id.clone()), links.clone()));
            }
            Some(Vec::new())
        }
        RemoteEvent::LinkCreated(Err(error)) | RemoteEvent::LinkDeleted { answer: Err(error), .. } => {
            toast::error(app, &error.message);
            Some(after_change(app))
        }
        RemoteEvent::LinkCreated(Ok(_)) | RemoteEvent::LinkDeleted { answer: Ok(()), .. } => {
            Some(after_change(app))
        }
        _ => None,
    }
}

/// `queryCache.invalidate(linkKeys.all)`: the lists are asked for again.
fn after_change(app: &mut App) -> Vec<Command> {
    match picker(app) {
        Some(open) => refetch(&open.kind, &open.id),
        None => vec![Command::Remote(RemoteRequest::Links)],
    }
}

// --- drawing -------------------------------------------------------------------------------------

/// Where the picker goes, and how many rows it shows.
pub fn area(screen: Rect) -> (Rect, u16) {
    let rows = MAX_ROWS.min(screen.height.saturating_sub(8)).max(1);
    let width = WIDTH.min(screen.width.saturating_sub(4)).max(screen.width.min(20));
    let height = (rows + 4).min(screen.height);
    let x = screen.x + (screen.width - width) / 2;
    let y = screen.y + (screen.height.saturating_sub(height) / 4).min(4);
    (Rect { x, y, width, height }, rows)
}

/// What each line of the list shows: a section label, or a row by its index.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Line {
    Heading(&'static str),
    Row(usize),
    Empty,
}

fn lines(rows: &[Row]) -> Vec<Line> {
    let linked = rows.iter().filter(|row| matches!(row, Row::Linked { .. })).count();
    let mut out = Vec::new();
    if linked > 0 {
        out.push(Line::Heading(LINKED));
        out.extend((0..linked).map(Line::Row));
        out.push(Line::Heading(ADD));
    }
    if rows.len() == linked {
        out.push(Line::Empty);
    }
    out.extend((linked..rows.len()).map(Line::Row));
    out
}

pub fn render(app: &mut App, frame: &mut Frame, screen: Rect) {
    let Some(open) = picker(app).cloned() else { return };
    let theme = app.theme.clone();
    let (popup, shown_rows) = area(screen);
    if popup.width < 12 || popup.height < 5 {
        return;
    }
    let rows = rows(app, &open);
    let lines = lines(&rows);
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let muted = base.fg(theme.muted);
    frame.render_widget(Clear, popup);
    let block = Block::new()
        .borders(Borders::ALL)
        .border_style(muted)
        .title(" link picker ")
        .title_style(muted)
        .style(base);
    frame.render_widget(block, popup);
    let inner = usize::from(popup.width - 2);
    let field_y = popup.y + 1;
    let buffer = frame.buffer_mut();
    buffer.set_string(popup.x + 2, field_y, "›", base.fg(theme.accent));
    let field_x = popup.x + 4;
    let room = inner.saturating_sub(4);
    let cursor_x = if open.query.is_empty() {
        buffer.set_string(field_x, field_y, fit(PLACEHOLDER, room), muted);
        field_x
    } else {
        let mut text = open.query.as_str();
        while text.width() > room {
            let mut chars = text.chars();
            chars.next();
            text = chars.as_str();
        }
        buffer.set_string(field_x, field_y, text, base);
        field_x + text.width() as u16
    };
    let list = Rect { x: popup.x + 1, y: popup.y + 2, width: popup.width - 2, height: shown_rows };
    // Keep the highlighted row in view.
    let active_line = lines.iter().position(|line| *line == Line::Row(open.active)).unwrap_or(0);
    let mut offset = open.offset;
    if active_line < offset {
        offset = active_line.saturating_sub(1);
    } else if active_line >= offset + usize::from(shown_rows) {
        offset = active_line + 1 - usize::from(shown_rows);
    }
    for (index, line) in lines.iter().enumerate().skip(offset).take(usize::from(shown_rows)) {
        let y = list.y + (index - offset) as u16;
        match line {
            Line::Heading(text) => {
                buffer.set_string(list.x + 1, y, *text, muted.add_modifier(Modifier::BOLD))
            }
            Line::Empty => buffer.set_string(list.x + 1, y, NO_MATCHES, muted),
            Line::Row(at) => {
                let style =
                    if *at == open.active { base.bg(theme.hover).add_modifier(Modifier::BOLD) } else { base };
                buffer.set_style(Rect { y, height: 1, ..list }, style);
                let (label, tail) = match &rows[*at] {
                    Row::Linked { label, .. } => (label.as_str(), REMOVE_MARK),
                    Row::Suggestion { kind, label, .. } => (label.as_str(), kind.as_str()),
                };
                let room = inner.saturating_sub(3 + tail.width());
                buffer.set_string(list.x + 1, y, fit(label, room), style);
                let x = list.right() - 1 - tail.width() as u16;
                buffer.set_string(x, y, tail, style.fg(theme.muted).remove_modifier(Modifier::BOLD));
            }
        }
    }
    buffer.set_string(popup.x + 2, popup.bottom() - 2, fit(HINTS, inner.saturating_sub(2)), muted);
    if let Some(picker) = picker_mut(app) {
        picker.offset = offset;
    }
    frame.set_cursor_position((cursor_x.min(popup.right().saturating_sub(2)), field_y));
}

/// A press while the picker is open: a row is chosen (a linked row only on its `×`); a press
/// outside closes it, as the desktop's backdrop does.
pub fn click(app: &mut App, screen: Rect, column: u16, row: u16) -> Vec<Command> {
    let Some(open) = picker(app).cloned() else { return Vec::new() };
    let (popup, shown_rows) = area(screen);
    if !popup.contains((column, row).into()) {
        shell::close_popup(app);
        return Vec::new();
    }
    let list = Rect { x: popup.x + 1, y: popup.y + 2, width: popup.width - 2, height: shown_rows };
    if !list.contains((column, row).into()) {
        return Vec::new();
    }
    let rows = rows(app, &open);
    let lines = lines(&rows);
    let Some(Line::Row(at)) = lines.get(open.offset + usize::from(row - list.y)).cloned() else {
        return Vec::new();
    };
    if let Row::Linked { .. } = &rows[at]
        && column + 2 != list.right()
    {
        return Vec::new();
    }
    if let Some(picker) = picker_mut(app) {
        picker.active = at;
    }
    choose(app, rows[at].clone())
}
