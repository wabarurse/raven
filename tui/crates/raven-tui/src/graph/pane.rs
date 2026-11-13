//! The graph's settings pane (G9–G14): `GraphPane.svelte`'s options popover as a column beside
//! the canvas — scope, the search field, the local-graph focus, filters, colour groups,
//! display, forces and saved views, in the desktop's order and words.
//!
//! One row per option. Up and Down move between rows, Left and Right change a slider or move
//! between the parts of a row (a group's colour, query and remove button), Enter presses, and
//! typing goes into the row's text.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::graph::{GraphGroup, GraphSettings, Scope};
use unicode_width::UnicodeWidthStr;

use super::canvas::{NEW_GROUP_COLOR, PALETTE, hex, swatch};
use super::{close_pane, new_view, open_view, patch, remove_view, restore_defaults};
use crate::app::App;
use crate::event::Command;
use crate::screens::{GRAPH, GRAPH_PANE, fit};

pub const TITLE: &str = "graph settings";
pub const SEARCH_PLACEHOLDER: &str = "filter by name or tag:topic";
pub const GROUP_PLACEHOLDER: &str = "name or tag:topic";
pub const GLOBAL_GRAPH: &str = "global graph";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Toggle {
    Incoming,
    Outgoing,
    Neighbors,
    Orphans,
    ExistingOnly,
    Tags,
    Attachments,
    Arrows,
}

impl Toggle {
    pub fn label(self) -> &'static str {
        match self {
            Self::Incoming => "incoming links",
            Self::Outgoing => "outgoing links",
            Self::Neighbors => "neighbor links",
            Self::Orphans => "orphans",
            Self::ExistingOnly => "existing notes only",
            Self::Tags => "tags",
            Self::Attachments => "attachments",
            Self::Arrows => "arrows",
        }
    }

    fn field(self, settings: &mut GraphSettings) -> &mut bool {
        match self {
            Self::Incoming => &mut settings.incoming,
            Self::Outgoing => &mut settings.outgoing,
            Self::Neighbors => &mut settings.neighbors,
            Self::Orphans => &mut settings.orphans,
            Self::ExistingOnly => &mut settings.existing_only,
            Self::Tags => &mut settings.tags,
            Self::Attachments => &mut settings.attachments,
            Self::Arrows => &mut settings.arrows,
        }
    }

    pub fn get(self, settings: &GraphSettings) -> bool {
        *self.field(&mut settings.clone())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Slider {
    Depth,
    Labels,
    NodeSize,
    LinkWidth,
    Repel,
}

impl Slider {
    pub fn label(self) -> &'static str {
        match self {
            Self::Depth => "depth",
            Self::Labels => "labels",
            Self::NodeSize => "node size",
            Self::LinkWidth => "link thickness",
            Self::Repel => "repulsion",
        }
    }

    /// The desktop's `min`, `max` and `step`.
    pub fn range(self) -> (f64, f64, f64) {
        match self {
            Self::Depth => (1.0, 5.0, 1.0),
            Self::Labels => (0.0, 2.0, 0.1),
            Self::NodeSize | Self::LinkWidth => (0.5, 3.0, 0.1),
            Self::Repel => (20.0, 800.0, 10.0),
        }
    }

    pub fn get(self, settings: &GraphSettings) -> f64 {
        match self {
            Self::Depth => f64::from(settings.depth),
            Self::Labels => settings.labels,
            Self::NodeSize => settings.node_size,
            Self::LinkWidth => settings.link_width,
            Self::Repel => settings.repel,
        }
    }

    fn set(self, settings: &mut GraphSettings, value: f64) {
        let (min, max, step) = self.range();
        // On the slider's steps, without the dust floating-point steps leave behind.
        let value = (((value - min) / step).round() * step + min).clamp(min, max);
        let value = (value * 100.0).round() / 100.0;
        match self {
            Self::Depth => settings.depth = value as u8,
            Self::Labels => settings.labels = value,
            Self::NodeSize => settings.node_size = value,
            Self::LinkWidth => settings.link_width = value,
            Self::Repel => settings.repel = value,
        }
    }

    /// `toFixed(0)` for depth and repulsion, `toFixed(2)` for the rest.
    pub fn format(self, value: f64) -> String {
        match self {
            Self::Depth | Self::Repel => format!("{value:.0}"),
            _ => format!("{value:.2}"),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    Section(&'static str),
    /// everything / notes only.
    Scope,
    Search,
    /// global graph / around: a note.
    Focus,
    Slider(Slider),
    Toggle(Toggle),
    /// A colour group: its colour, its query, its remove button.
    Group(usize),
    AddGroup,
    /// A saved view: its name, "open", its remove button.
    View(usize),
    NewGraph,
    Restore,
}

/// The parts of a group's or a saved view's row.
pub const PART_COLOR: usize = 0;
pub const PART_QUERY: usize = 1;
pub const PART_NAME: usize = 0;
pub const PART_OPEN: usize = 1;
pub const PART_REMOVE: usize = 2;

#[derive(Clone, Debug)]
pub struct State {
    pub open: bool,
    /// The row the keyboard is on, and the part of it.
    pub selected: Row,
    pub part: usize,
    /// The first row shown.
    pub scroll: usize,
    /// A group colour being typed, until it is `#` and six hex digits.
    pub draft: Option<String>,
    /// What was typed on the focus row to find a note by title.
    pub find: String,
}

impl Default for State {
    fn default() -> Self {
        Self { open: false, selected: Row::Scope, part: 0, scroll: 0, draft: None, find: String::new() }
    }
}

/// The pane's rows for the settings in force.
pub fn rows(app: &App) -> Vec<Row> {
    let settings = &app.graph.settings;
    let mut rows = vec![Row::Section("scope"), Row::Scope, Row::Search, Row::Focus];
    if !settings.focus.is_empty() {
        rows.push(Row::Slider(Slider::Depth));
        rows.extend([Toggle::Incoming, Toggle::Outgoing, Toggle::Neighbors].map(Row::Toggle));
    }
    rows.push(Row::Section("filters"));
    rows.extend([Toggle::Orphans, Toggle::ExistingOnly, Toggle::Tags, Toggle::Attachments].map(Row::Toggle));
    rows.push(Row::Section("groups"));
    rows.extend((0..settings.groups.len()).map(Row::Group));
    rows.push(Row::AddGroup);
    rows.push(Row::Section("display"));
    rows.push(Row::Toggle(Toggle::Arrows));
    rows.extend([Slider::Labels, Slider::NodeSize, Slider::LinkWidth].map(Row::Slider));
    rows.push(Row::Section("forces"));
    rows.push(Row::Slider(Slider::Repel));
    rows.push(Row::Section("saved views"));
    rows.extend((0..app.graph.views.len()).map(Row::View));
    rows.extend([Row::NewGraph, Row::Restore]);
    rows
}

fn selectable(row: &Row) -> bool {
    !matches!(row, Row::Section(_))
}

fn position(app: &App, rows: &[Row]) -> usize {
    rows.iter().position(|row| *row == app.graph.pane.selected).unwrap_or(1)
}

/// The selected row may be gone (a group was removed, the focus rows left): the nearest one
/// that can be selected takes the keyboard.
pub fn clamp(app: &mut App) {
    let rows = rows(app);
    if !rows.contains(&app.graph.pane.selected) {
        let fallback = match &app.graph.pane.selected {
            Row::Group(at) if *at > 0 => Row::Group(at - 1),
            Row::Group(_) => Row::AddGroup,
            Row::View(at) if *at > 0 => Row::View(at - 1),
            Row::View(_) => Row::NewGraph,
            _ => Row::Focus,
        };
        app.graph.pane.selected = fallback;
        app.graph.pane.part = default_part(&app.graph.pane.selected);
        app.graph.pane.draft = None;
    }
}

fn default_part(row: &Row) -> usize {
    match row {
        Row::Group(_) => PART_QUERY,
        _ => 0,
    }
}

/// Puts the keyboard on a row.
pub fn select(app: &mut App, row: &Row) {
    let pane = &mut app.graph.pane;
    if pane.selected != *row {
        pane.selected = row.clone();
        pane.part = default_part(row);
        pane.draft = None;
        pane.find.clear();
    }
    clamp(app);
}

/// Up and Down.
pub fn step(app: &mut App, by: isize) {
    let rows = rows(app);
    let mut at = position(app, &rows) as isize;
    loop {
        at += by.signum();
        match rows.get(at as usize).filter(|_| at >= 0) {
            None => return,
            Some(row) if selectable(row) => {
                let row = row.clone();
                select(app, &row);
                return;
            }
            Some(_) => {}
        }
    }
}

fn set_scope(app: &mut App, scope: Scope) {
    // `patch({ scope, focus: '', orphans: scope === 'notes' })`
    if app.graph.settings.scope != scope {
        patch(app, |settings| {
            settings.scope = scope;
            settings.focus.clear();
            settings.orphans = scope == Scope::Notes;
        });
        clamp(app);
    }
}

fn toggle(app: &mut App, which: Toggle, to: Option<bool>) {
    patch(app, |settings| {
        let field = which.field(settings);
        *field = to.unwrap_or(!*field);
    });
}

fn slide(app: &mut App, which: Slider, to: f64) {
    patch(app, |settings| which.set(settings, to));
}

/// The notes the focus row steps through, and the one in force.
fn focus_at(app: &App) -> Option<usize> {
    let id = app.graph.settings.focus.strip_prefix("note:")?;
    app.notes.iter().position(|note| note.id == id)
}

fn set_focus_note(app: &mut App, at: Option<usize>) {
    let focus =
        at.and_then(|at| app.notes.get(at)).map(|note| format!("note:{}", note.id)).unwrap_or_default();
    patch(app, |settings| settings.focus = focus);
}

/// Left and Right: a slider moves a step, a row with parts moves between them, a choice changes.
pub fn side(app: &mut App, by: isize) {
    match app.graph.pane.selected.clone() {
        Row::Scope => set_scope(app, if by > 0 { Scope::Notes } else { Scope::All }),
        Row::Slider(which) => {
            let (_, _, step) = which.range();
            let value = which.get(&app.graph.settings) + step * by as f64;
            slide(app, which, value);
        }
        Row::Toggle(which) => toggle(app, which, Some(by > 0)),
        Row::Focus => {
            let count = app.notes.len() as isize;
            // "global graph" comes before the first note.
            let at = focus_at(app).map_or(-1, |at| at as isize) + by;
            app.graph.pane.find.clear();
            set_focus_note(app, (at >= 0).then_some(at.min(count - 1) as usize).filter(|_| count > 0));
        }
        Row::Group(_) | Row::View(_) => {
            let pane = &mut app.graph.pane;
            pane.part = (pane.part as isize + by).clamp(0, PART_REMOVE as isize) as usize;
            pane.draft = None;
        }
        _ => {}
    }
}

fn next_color(color: &str) -> &'static str {
    let at = PALETTE.iter().position(|other| other.eq_ignore_ascii_case(color));
    PALETTE[at.map_or(0, |at| (at + 1) % PALETTE.len())]
}

fn set_group(app: &mut App, at: usize, change: impl FnOnce(&mut GraphGroup)) {
    patch(app, |settings| {
        if let Some(group) = settings.groups.get_mut(at) {
            change(group);
        }
    });
}

/// Enter (and a click): presses the row.
pub fn activate(app: &mut App) -> Vec<Command> {
    let part = app.graph.pane.part;
    match app.graph.pane.selected.clone() {
        Row::Scope => {
            let next = if app.graph.settings.scope == Scope::All { Scope::Notes } else { Scope::All };
            set_scope(app, next);
        }
        Row::Toggle(which) => toggle(app, which, None),
        Row::Group(at) if part == PART_COLOR => {
            app.graph.pane.draft = None;
            set_group(app, at, |group| group.color = next_color(&group.color).to_owned());
        }
        Row::Group(at) if part == PART_REMOVE => {
            patch(app, |settings| {
                if at < settings.groups.len() {
                    settings.groups.remove(at);
                }
            });
            clamp(app);
        }
        Row::AddGroup => {
            patch(app, |settings| {
                settings.groups.push(GraphGroup { query: String::new(), color: NEW_GROUP_COLOR.to_owned() });
            });
            let at = app.graph.settings.groups.len() - 1;
            select(app, &Row::Group(at));
        }
        Row::View(at) if part == PART_OPEN => {
            open_view(app, at);
            clamp(app);
        }
        Row::View(at) if part == PART_REMOVE => {
            remove_view(app, at);
            clamp(app);
        }
        Row::NewGraph => {
            new_view(app);
            let at = app.graph.views.len() - 1;
            select(app, &Row::View(at));
        }
        Row::Restore => {
            restore_defaults(app);
            clamp(app);
        }
        _ => {}
    }
    Vec::new()
}

/// What typing changes on the selected row, if it has text.
enum Field {
    Query,
    GroupQuery(usize),
    GroupColor(usize),
    ViewName(usize),
    Find,
}

fn field(app: &App) -> Option<Field> {
    let part = app.graph.pane.part;
    match &app.graph.pane.selected {
        Row::Search => Some(Field::Query),
        Row::Focus => Some(Field::Find),
        Row::Group(at) if part == PART_QUERY => Some(Field::GroupQuery(*at)),
        Row::Group(at) if part == PART_COLOR => Some(Field::GroupColor(*at)),
        Row::View(at) if part == PART_NAME => Some(Field::ViewName(*at)),
        _ => None,
    }
}

fn set_color_draft(app: &mut App, at: usize, draft: String) {
    if hex(&draft).is_some() {
        app.graph.pane.draft = None;
        set_group(app, at, |group| group.color = draft.to_lowercase());
    } else {
        app.graph.pane.draft = Some(draft);
    }
}

/// Finds the first note whose title holds what was typed on the focus row.
fn find_focus(app: &mut App) {
    let wanted = app.graph.pane.find.to_lowercase();
    if wanted.is_empty() {
        return;
    }
    let found = app.notes.iter().position(|note| note.title.to_lowercase().contains(&wanted));
    if found.is_some() {
        set_focus_note(app, found);
    }
}

/// Typed or pasted text.
pub fn text(app: &mut App, typed: &str) -> Vec<Command> {
    let typed: String = typed.chars().filter(|c| !c.is_control()).collect();
    if typed.is_empty() {
        return Vec::new();
    }
    match field(app) {
        Some(Field::Query) => patch(app, |settings| settings.query.push_str(&typed)),
        Some(Field::GroupQuery(at)) => set_group(app, at, |group| group.query.push_str(&typed)),
        Some(Field::GroupColor(at)) => {
            let mut draft = app.graph.pane.draft.clone().unwrap_or_default();
            for c in typed.chars().filter(|c| *c == '#' || c.is_ascii_hexdigit()) {
                if draft.is_empty() && c != '#' {
                    draft.push('#');
                }
                if draft.len() < 7 && (c != '#' || draft.is_empty()) {
                    draft.push(c);
                }
            }
            set_color_draft(app, at, draft);
        }
        Some(Field::ViewName(at)) => {
            if let Some(view) = app.graph.views.get_mut(at) {
                view.name.push_str(&typed);
            }
        }
        Some(Field::Find) => {
            app.graph.pane.find.push_str(&typed);
            find_focus(app);
        }
        // Space presses a switch or a button, as on the desktop.
        None if typed == " " => return activate(app),
        None => {}
    }
    Vec::new()
}

/// Backspace.
pub fn erase(app: &mut App) {
    match field(app) {
        Some(Field::Query) => patch(app, |settings| {
            settings.query.pop();
        }),
        Some(Field::GroupQuery(at)) => set_group(app, at, |group| {
            group.query.pop();
        }),
        Some(Field::GroupColor(at)) => {
            let current =
                app.graph.settings.groups.get(at).map(|group| group.color.clone()).unwrap_or_default();
            let mut draft = app.graph.pane.draft.clone().unwrap_or(current);
            draft.pop();
            app.graph.pane.draft = Some(draft);
        }
        Some(Field::ViewName(at)) => {
            if let Some(view) = app.graph.views.get_mut(at) {
                view.name.pop();
            }
        }
        Some(Field::Find) => {
            app.graph.pane.find.pop();
            find_focus(app);
        }
        None => {}
    }
}

/// Esc: the pane closes and the keyboard goes back to the canvas.
pub fn close(app: &mut App) {
    close_pane(app);
}

/// Tab: the keyboard goes to the canvas; the pane stays.
pub fn leave(app: &mut App) {
    app.set_focus(GRAPH);
}

// --- geometry: one place for where things are, for drawing and for the pointer ------------------

/// The rows' columns: after the border and a space, to one short of the pane's edge.
fn content(area: Rect) -> (u16, u16) {
    (area.x + 2, area.width.saturating_sub(3))
}

fn spans(row: &Row, area: Rect) -> [(u16, u16); 3] {
    let (x, width) = content(area);
    let end = x + width;
    match row {
        // `■ #a78bfa`, the query, `✕`.
        Row::Group(_) => [(x, x + 9), (x + 10, end.saturating_sub(2)), (end.saturating_sub(1), end)],
        // The name, `◈ open`, `✕`.
        Row::View(_) => [
            (x, end.saturating_sub(10)),
            (end.saturating_sub(9), end.saturating_sub(3)),
            (end.saturating_sub(1), end),
        ],
        // `everything`, `notes only`.
        Row::Scope => [(x, x + 10), (x + 12, x + 22), (0, 0)],
        // The label, the bar, the value.
        Row::Slider(_) => [(x, x + 15), (x + 15, end.saturating_sub(6)), (end.saturating_sub(5), end)],
        _ => [(x, end), (0, 0), (0, 0)],
    }
}

fn shown_rows(area: Rect) -> usize {
    usize::from(area.height.saturating_sub(1))
}

/// Keeps the selected row among the ones shown.
fn reveal(app: &mut App, rows: &[Row], area: Rect) {
    let shown = shown_rows(area).max(1);
    let at = position(app, rows);
    let pane = &mut app.graph.pane;
    // A section label stays in sight above its first row.
    let top = if at > 0 && matches!(rows[at - 1], Row::Section(_)) { at - 1 } else { at };
    if top < pane.scroll {
        pane.scroll = top;
    } else if at >= pane.scroll + shown {
        pane.scroll = at + 1 - shown;
    }
    pane.scroll = pane.scroll.min(rows.len().saturating_sub(shown));
}

/// The wheel over the pane.
pub fn scroll(app: &mut App, by: isize, area: Rect) {
    let rows = rows(app);
    let most = rows.len().saturating_sub(shown_rows(area).max(1)) as isize;
    let pane = &mut app.graph.pane;
    pane.scroll = (pane.scroll as isize + by).clamp(0, most.max(0)) as usize;
}

/// A press in the pane: the row under it is selected and pressed.
pub fn click(app: &mut App, column: u16, row: u16, area: Rect) -> Vec<Command> {
    app.set_focus(GRAPH_PANE);
    if row <= area.y {
        return Vec::new();
    }
    let rows = rows(app);
    let at = app.graph.pane.scroll + usize::from(row - area.y - 1);
    let Some(hit) = rows.get(at).filter(|row| selectable(row)).cloned() else { return Vec::new() };
    select(app, &hit);
    let spans = spans(&hit, area);
    let part = spans.iter().position(|(from, to)| (*from..*to).contains(&column));
    match &hit {
        Row::Scope => {
            match part {
                Some(0) => set_scope(app, Scope::All),
                Some(1) => set_scope(app, Scope::Notes),
                _ => {}
            }
            Vec::new()
        }
        Row::Slider(which) => {
            let (from, to) = spans[1];
            if (from..to).contains(&column) && to - from > 1 {
                let (min, max, _) = which.range();
                let share = f64::from(column - from) / f64::from(to - from - 1);
                slide(app, *which, min + (max - min) * share);
            }
            Vec::new()
        }
        Row::Group(_) | Row::View(_) => {
            let Some(part) = part else { return Vec::new() };
            app.graph.pane.part = part;
            app.graph.pane.draft = None;
            // The text parts take the keyboard; the rest are buttons.
            let text = matches!((&hit, part), (Row::Group(_), PART_QUERY) | (Row::View(_), PART_NAME));
            if text { Vec::new() } else { activate(app) }
        }
        Row::Search | Row::Focus => Vec::new(),
        _ => activate(app),
    }
}

// --- drawing -----------------------------------------------------------------------------------

/// Draws the pane into `area`.
pub fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    if area.width < 8 || area.height == 0 {
        return;
    }
    let rows = rows(app);
    clamp(app);
    reveal(app, &rows, area);
    let theme = &app.theme;
    let focused = app.focus == GRAPH_PANE;
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let muted = base.fg(theme.muted);
    let accent = base.fg(theme.accent);
    frame.render_widget(Block::new().style(base), area);
    let buffer = frame.buffer_mut();
    for y in area.y..area.bottom() {
        buffer.set_string(area.x, y, "│", base.fg(theme.border));
    }
    let (x, width) = content(area);
    let title_style =
        if focused { base.add_modifier(Modifier::BOLD) } else { muted.add_modifier(Modifier::BOLD) };
    buffer.set_string(x, area.y, fit(TITLE, usize::from(width)), title_style);
    let hint = "esc";
    if usize::from(width) > TITLE.len() + hint.len() + 2 {
        buffer.set_string(x + width - hint.len() as u16, area.y, hint, muted);
    }

    let settings = &app.graph.settings;
    let pane = &app.graph.pane;
    let selected_at = position(app, &rows);
    for (line, at) in (pane.scroll..rows.len()).enumerate().take(shown_rows(area)) {
        let y = area.y + 1 + line as u16;
        let row = &rows[at];
        let selected = at == selected_at;
        let on = selected && focused;
        let line_style = if on { base.bg(theme.hover) } else { base };
        if selected {
            buffer.set_style(Rect::new(area.x + 1, y, area.width - 1, 1), line_style);
            buffer.set_string(area.x + 1, y, if focused { "▎" } else { " " }, line_style.fg(theme.accent));
        }
        let muted = line_style.fg(theme.muted);
        let accent = if on { accent.bg(theme.hover) } else { accent };
        let spans = spans(row, area);
        // The part of a row the keyboard is on.
        let part_style = |part: usize, style: Style| {
            if on && pane.part == part {
                style.add_modifier(Modifier::BOLD | Modifier::UNDERLINED)
            } else {
                style
            }
        };
        let put = |buffer: &mut ratatui::buffer::Buffer, (from, to): (u16, u16), text: &str, style: Style| {
            if to > from {
                buffer.set_string(from, y, fit(text, usize::from(to - from)), style);
            }
        };
        let cursor = |text: &str, editing: bool| if editing { format!("{text}▏") } else { text.to_owned() };
        match row {
            Row::Section(label) => {
                let rule = "─".repeat(usize::from(width).saturating_sub(label.width() + 3));
                buffer.set_string(x, y, format!("─ {label} "), base.fg(theme.muted));
                buffer.set_string(x + label.width() as u16 + 3, y, rule, base.fg(theme.border));
            }
            Row::Scope => {
                for (part, (scope, label)) in
                    [(Scope::All, "everything"), (Scope::Notes, "notes only")].iter().enumerate()
                {
                    let chosen = settings.scope == *scope;
                    let style = if chosen { accent.add_modifier(Modifier::BOLD) } else { muted };
                    put(buffer, spans[part], label, style);
                }
            }
            Row::Search => {
                let editing = on;
                if settings.query.is_empty() && !editing {
                    put(buffer, spans[0], &format!("⌕ {SEARCH_PLACEHOLDER}"), muted);
                } else {
                    put(buffer, spans[0], &format!("⌕ {}", cursor(&settings.query, editing)), line_style);
                }
            }
            Row::Focus => {
                let title = focus_at(app).and_then(|at| app.notes.get(at)).map(|note| note.title.as_str());
                let text = match (title, settings.focus.is_empty()) {
                    (_, true) => format!("◎ {GLOBAL_GRAPH}"),
                    (Some(title), _) => {
                        format!("◎ around: {}", if title.is_empty() { "untitled" } else { title })
                    }
                    // A focus that is no note of this device (deleted, or written elsewhere).
                    (None, _) => "◎ around: a note that is gone".to_owned(),
                };
                put(buffer, spans[0], &text, line_style);
                if on {
                    let hint = if pane.find.is_empty() {
                        "‹ ›".to_owned()
                    } else {
                        format!("find: {}", pane.find)
                    };
                    let from = (x + width).saturating_sub(hint.width() as u16);
                    if from > x + text.width() as u16 {
                        buffer.set_string(from, y, hint, muted);
                    }
                }
            }
            Row::Slider(which) => {
                let value = which.get(settings);
                let (min, max, _) = which.range();
                put(buffer, spans[0], which.label(), line_style);
                let (from, to) = spans[1];
                if to > from + 1 {
                    let cells = to - from;
                    let knob = (((value - min) / (max - min)) * f64::from(cells - 1)).round() as u16;
                    for cell in 0..cells {
                        let (glyph, style) = match cell.cmp(&knob) {
                            std::cmp::Ordering::Less => ("━", accent),
                            std::cmp::Ordering::Equal => ("●", accent.add_modifier(Modifier::BOLD)),
                            std::cmp::Ordering::Greater => ("─", line_style.fg(theme.border)),
                        };
                        buffer.set_string(from + cell, y, glyph, style);
                    }
                }
                let shown = which.format(value);
                let (from, to) = spans[2];
                if to > from {
                    buffer.set_string(to.saturating_sub(shown.width() as u16).max(from), y, shown, muted);
                }
            }
            Row::Toggle(which) => {
                let checked = which.get(settings);
                put(buffer, (x, (x + width).saturating_sub(4)), which.label(), line_style);
                let mark = if checked { "[x]" } else { "[ ]" };
                buffer.set_string(
                    (x + width).saturating_sub(3),
                    y,
                    mark,
                    if checked { accent } else { muted },
                );
            }
            Row::Group(index) => {
                let Some(group) = settings.groups.get(*index) else { continue };
                let editing_color = on && pane.part == PART_COLOR;
                let color = pane.draft.as_deref().filter(|_| editing_color).unwrap_or(&group.color);
                buffer.set_string(x, y, "■", line_style.fg(swatch(theme, &group.color)));
                put(buffer, (x + 2, spans[0].1), color, part_style(PART_COLOR, muted));
                let editing = on && pane.part == PART_QUERY;
                if group.query.is_empty() && !editing {
                    put(buffer, spans[1], GROUP_PLACEHOLDER, muted);
                } else {
                    put(buffer, spans[1], &cursor(&group.query, editing), line_style);
                }
                put(buffer, spans[2], "✕", part_style(PART_REMOVE, muted));
            }
            Row::View(index) => {
                let Some(view) = app.graph.views.get(*index) else { continue };
                let active = app.graph.active_view.as_deref() == Some(view.id.as_str());
                let editing = on && pane.part == PART_NAME;
                let style = if active { accent.add_modifier(Modifier::BOLD) } else { line_style };
                put(buffer, spans[0], &cursor(&view.name, editing), style);
                put(buffer, spans[1], "◈ open", part_style(PART_OPEN, muted));
                put(buffer, spans[2], "✕", part_style(PART_REMOVE, muted));
            }
            Row::AddGroup => put(buffer, spans[0], "+ add group", accent),
            Row::NewGraph => put(buffer, spans[0], "+ new graph", accent),
            Row::Restore => put(buffer, spans[0], "↺ restore default settings", line_style),
        }
    }
}
