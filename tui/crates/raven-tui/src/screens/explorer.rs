//! The explorer: the note list (X1) with its "+" (X6), the notes / bookmarks / trash sections
//! (X2), the sort menu (X4), date groups (X5), row actions (X7) and the trash (X8) — what
//! `NotesList.svelte` and `LibraryHeader.svelte` show in the desktop's pane layout. Bookmarked
//! notes come first, then the `twozero.notes.sort` order. The desktop's pane has no search
//! section: the spotlight is its search.

use std::collections::HashSet;

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Paragraph, Wrap};
use raven_core::Note;
use raven_core::date_groups::{group_by_date, plural};
use raven_store::settings::keys;
use unicode_width::UnicodeWidthStr;

use super::{EXPLORER, ScreenSpec, fit, footer, no_text};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::keymap::Context;
use crate::shell::{self, MenuKind, View};

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: EXPLORER, context: Some(Context::Explorer), render, mouse, text: no_text };

/// Rows above the list: the strip with the sort menu and "+", then the section tabs.
pub const HEADER_ROWS: u16 = 2;
const WHEEL_ROWS: usize = 3;
pub const EMPTY: &str = "no notes yet. press + to write one.";
pub const EMPTY_BOOKMARKS: &str = "bookmark a note to see it here.";
pub const EMPTY_TRASH: &str = "nothing in trash.";
/// The handwritten list belongs to a later phase; the ribbon's second view says so.
pub const HNOTES_PLACEHOLDER: &str = "handwritten notes are not in this build yet.";
pub const TRY_AGAIN: &str = "try again";
pub const BOOKMARK_MARK: &str = "★";
pub const PUBLIC_MARK: &str = "◍";
pub const SORT_MARK: &str = "⇅";
pub const RESTORE_MARK: &str = "↺";
pub const DELETE_MARK: &str = "✕";

/// `twozero.notes.sort`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Sort {
    #[default]
    Updated,
    Created,
    Title,
}

impl Sort {
    pub fn from_setting(value: Option<&str>) -> Self {
        match value {
            Some("created") => Self::Created,
            Some("title") => Self::Title,
            _ => Self::Updated,
        }
    }

    /// The value `twozero.notes.sort` holds.
    pub const fn setting(self) -> &'static str {
        match self {
            Self::Updated => "updated",
            Self::Created => "created",
            Self::Title => "title",
        }
    }
}

/// The order of the list: indexes into `notes`.
pub fn order(notes: &[Note], sort: Sort) -> Vec<usize> {
    let mut order: Vec<usize> = (0..notes.len()).collect();
    order.sort_by(|&a, &b| {
        let (a, b) = (&notes[a], &notes[b]);
        b.is_bookmarked.cmp(&a.is_bookmarked).then_with(|| match sort {
            Sort::Title => a.title.to_lowercase().cmp(&b.title.to_lowercase()),
            Sort::Updated => b.updated_at.cmp(&a.updated_at),
            Sort::Created => b.created_at.cmp(&a.created_at),
        })
    });
    order
}

/// The explorer's sections (X2): text tabs under the strip.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Section {
    #[default]
    Notes,
    Bookmarks,
    Trash,
}

impl Section {
    pub const ALL: [Section; 3] = [Section::Notes, Section::Bookmarks, Section::Trash];

    pub const fn label(self) -> &'static str {
        match self {
            Section::Notes => "notes",
            Section::Bookmarks => "bookmarks",
            Section::Trash => "trash",
        }
    }
}

/// One row of the list.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    /// A date group's heading (X5): "today", "2 notes". `open` is false while it is folded.
    Group { key: String, label: String, count: usize, open: bool },
    /// A note: its place in the section's source list (`App::notes`, or the trash).
    Note(usize),
}

/// The order `hold` keeps (`visible` in `NotesList.svelte`): what was on screen stays where it
/// was, in `held` order; anything new goes above it; anything gone drops out.
pub fn held_order(sorted: Vec<String>, held: &[String]) -> Vec<String> {
    let current: HashSet<&String> = sorted.iter().collect();
    let seen: HashSet<&String> = held.iter().collect();
    let mut out: Vec<String> = sorted.iter().filter(|id| !seen.contains(id)).cloned().collect();
    out.extend(held.iter().filter(|id| current.contains(id)).cloned());
    out
}

#[derive(Clone, Debug, Default)]
pub struct State {
    /// The row the keyboard is on.
    pub selected: usize,
    /// The first row shown.
    pub offset: usize,
    pub hidden: bool,
    /// The selection moved since the last frame, so the next one scrolls it into view. Unset,
    /// the wheel is free to scroll the selection out of sight.
    pub follow: bool,
    pub section: Section,
    /// The list as it is shown: headings and notes.
    pub rows: Vec<Row>,
    /// The folded date groups, as `date:<key>`.
    pub collapsed: HashSet<String>,
    /// Rows keep their order while this is set (a menu is open over them).
    pub hold: bool,
    held: Option<Vec<String>>,
}

impl State {
    /// Moves the selection by `by` rows within `count`, saturating at both ends.
    pub fn step(&mut self, by: isize, count: usize) {
        let last = count.saturating_sub(1) as isize;
        self.selected = (self.selected as isize).saturating_add(by).clamp(0, last.max(0)) as usize;
        self.follow |= by != 0;
    }

    /// Puts the selection on `row` and has the list scroll to it.
    pub fn select(&mut self, row: usize) {
        self.selected = row;
        self.follow = true;
    }

    /// Keeps the scroll offset within `count` rows shown `rows` at a time, scrolling just
    /// enough to show the selection if it moved.
    pub fn reveal(&mut self, rows: usize, count: usize) {
        if rows == 0 {
            return;
        }
        if std::mem::take(&mut self.follow) {
            if self.selected < self.offset {
                self.offset = self.selected;
            } else if self.selected >= self.offset + rows {
                self.offset = self.selected + 1 - rows;
            }
        }
        self.offset = self.offset.min(count.saturating_sub(rows));
    }
}

/// The list the section's rows point into.
pub fn source(app: &App) -> &[Note] {
    if app.explorer.section == Section::Trash { &app.shell.trash } else { &app.notes }
}

/// The note on a row, if the row is one.
pub fn note_at(app: &App, row: usize) -> Option<&Note> {
    match app.explorer.rows.get(row)? {
        Row::Note(at) => source(app).get(*at),
        Row::Group { .. } => None,
    }
}

/// Builds the rows again from the notes, the section, the sort and the folded groups. The
/// selection stays on `keep` (a note id), or on the row it was on; `reveal` scrolls to it even
/// when it did not move.
pub fn rebuild(app: &mut App, keep: Option<&str>, reveal: bool) {
    let was_empty = app.explorer.rows.is_empty();
    let keep_note =
        keep.map(str::to_owned).or_else(|| note_at(app, app.explorer.selected).map(|note| note.id.clone()));
    let keep_group = match app.explorer.rows.get(app.explorer.selected) {
        Some(Row::Group { key, .. }) => Some(key.clone()),
        _ => None,
    };
    let section = app.explorer.section;
    let sort = app.sort;
    // The list is shared, so the rows can be rebuilt while the explorer's state changes.
    let list = if section == Section::Trash { app.shell.trash.clone() } else { app.notes.clone() };
    let notes = list.as_slice();
    let mut order = order(notes, sort);
    if section == Section::Bookmarks {
        order.retain(|&at| notes[at].is_bookmarked);
    }
    if app.explorer.hold {
        let shown = || {
            app.explorer.rows.iter().filter_map(|row| match row {
                Row::Note(at) => notes.get(*at).map(|note| note.id.clone()),
                Row::Group { .. } => None,
            })
        };
        let held = app.explorer.held.clone().unwrap_or_else(|| shown().collect());
        let place: std::collections::HashMap<&str, usize> =
            order.iter().map(|&at| (notes[at].id.as_str(), at)).collect();
        let sorted = order.iter().map(|&at| notes[at].id.clone()).collect();
        order = held_order(sorted, &held).iter().filter_map(|id| place.get(id.as_str()).copied()).collect();
        app.explorer.held = Some(held);
    } else {
        app.explorer.held = None;
    }
    // X5: sorted by a time, the notes fold under date headings.
    let rows: Vec<Row> = if section == Section::Notes && sort != Sort::Title {
        let clock = app.shell.clock;
        let now = clock.wall_base + app.now as i64;
        fn updated<'a>(item: &'a (usize, &Note)) -> &'a str {
            &item.1.updated_at
        }
        fn created<'a>(item: &'a (usize, &Note)) -> &'a str {
            &item.1.created_at
        }
        let items = order.iter().map(|&at| (at, &notes[at]));
        let groups = if sort == Sort::Created {
            group_by_date(items, created, now, &clock.zone)
        } else {
            group_by_date(items, updated, now, &clock.zone)
        };
        let mut rows = Vec::with_capacity(order.len() + 8);
        for group in groups {
            let open = !app.explorer.collapsed.contains(&format!("date:{}", group.key));
            rows.push(Row::Group { key: group.key, label: group.label, count: group.items.len(), open });
            if open {
                rows.extend(group.items.into_iter().map(|(at, _)| Row::Note(at)));
            }
        }
        rows
    } else {
        order.into_iter().map(Row::Note).collect()
    };
    let id_of = |row: &Row| match row {
        Row::Note(at) => notes.get(*at).map(|note| note.id.as_str()),
        Row::Group { .. } => None,
    };
    let note_row = keep_note.as_deref().and_then(|id| rows.iter().position(|row| id_of(row) == Some(id)));
    let group_row = keep_group
        .and_then(|kept| rows.iter().position(|row| matches!(row, Row::Group { key, .. } if *key == kept)));
    let first_note = rows.iter().position(|row| matches!(row, Row::Note(_)));
    app.explorer.rows = rows;
    match (note_row, group_row) {
        (Some(row), _) if reveal || row != app.explorer.selected => app.explorer.select(row),
        (Some(_), _) => {}
        (None, Some(row)) => app.explorer.selected = row,
        // The first list starts on its first note, not on the heading above it.
        (None, None) if was_empty => app.explorer.selected = first_note.unwrap_or(0),
        (None, None) => {}
    }
    let count = app.explorer.rows.len();
    app.explorer.step(0, count);
}

/// X4: sets the order and keeps it (`twozero.notes.sort`).
pub fn set_sort(app: &mut App, sort: Sort) -> Vec<Command> {
    if app.sort == sort {
        return Vec::new();
    }
    app.sort = sort;
    rebuild(app, None, true);
    vec![Command::SaveSetting { key: keys::NOTES_SORT, value: sort.setting().into() }]
}

pub fn set_section(app: &mut App, section: Section) {
    if app.explorer.section == section {
        return;
    }
    app.explorer.section = section;
    app.explorer.rows.clear();
    app.explorer.selected = 0;
    app.explorer.offset = 0;
    rebuild(app, None, false);
}

/// Folds or unfolds the date group on a row.
fn toggle_group(app: &mut App, row: usize) {
    let Some(Row::Group { key, .. }) = app.explorer.rows.get(row) else { return };
    let key = format!("date:{key}");
    if !app.explorer.collapsed.remove(&key) {
        app.explorer.collapsed.insert(key);
    }
    rebuild(app, None, false);
}

/// Enter on the selected row: a note opens, a heading folds, a trashed note shows its actions.
pub fn activate(app: &mut App) -> Vec<Command> {
    if app.shell.load_error.is_some() && !app.loaded {
        return vec![Command::Store(StoreRequest::Load)];
    }
    let row = app.explorer.selected;
    match app.explorer.rows.get(row) {
        Some(Row::Group { .. }) => {
            toggle_group(app, row);
            Vec::new()
        }
        Some(Row::Note(_)) if app.explorer.section == Section::Trash => {
            open_row_menu(app, None);
            Vec::new()
        }
        Some(Row::Note(_)) => {
            let Some(id) = note_at(app, row).map(|note| note.id.clone()) else { return Vec::new() };
            app.open_note(&id)
        }
        None => Vec::new(),
    }
}

/// The rows between the header and the footer.
fn list_area(area: Rect, footer: Rect) -> Rect {
    let top = HEADER_ROWS.min(area.height);
    Rect { y: area.y + top, height: area.height - top - footer.height, ..area }
}

/// Where the selected row is on screen, for a menu opened from the keyboard.
fn selected_cell(app: &App) -> (u16, u16) {
    let Some(area) = app.layout().explorer else { return (0, 0) };
    let row = app.explorer.selected.saturating_sub(app.explorer.offset) as u16;
    (area.x + 3, (area.y + HEADER_ROWS + row + 1).min(area.bottom()))
}

/// S8: the selected row's menu (`m`, or a right click).
pub fn open_row_menu(app: &mut App, at: Option<(u16, u16)>) {
    let Some(id) = note_at(app, app.explorer.selected).map(|note| note.id.clone()) else { return };
    let at = at.unwrap_or_else(|| selected_cell(app));
    let trashed = app.explorer.section == Section::Trash;
    shell::menu::open(app, MenuKind::Row { id, trashed }, at);
}

pub fn open_sort_menu(app: &mut App) {
    let Some(area) = app.layout().explorer else { return };
    shell::menu::open(app, MenuKind::Sort, (area.right().saturating_sub(8), area.y + 1));
}

/// The section tabs on the header's second row: each with its first column and width.
pub fn section_cells(app: &App, area: Rect) -> Vec<(Section, u16, u16, String)> {
    let labels: Vec<(Section, String)> = Section::ALL
        .iter()
        .map(|&section| {
            let count = app.shell.trash.len();
            let label = if section == Section::Trash && count > 0 {
                format!("{} {count}", section.label())
            } else {
                section.label().to_owned()
            };
            (section, label)
        })
        .collect();
    let total: usize = labels.iter().map(|(_, label)| label.width()).sum();
    let gap = if total + 2 * 2 + 2 <= usize::from(area.width) { 2 } else { 1 };
    let mut x = area.x + 1;
    let mut cells = Vec::with_capacity(labels.len());
    for (section, label) in labels {
        let width = label.width() as u16;
        cells.push((section, x, width, label));
        x += width + gap;
    }
    cells
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let panel = Style::new().fg(theme.text).bg(theme.panel);
    let muted = panel.fg(theme.muted);
    frame.render_widget(Block::new().style(panel), area);
    if area.width < 6 || area.height == 0 {
        return;
    }
    let focused = app.focus == EXPLORER;
    let foot = footer::area(app, area, HEADER_ROWS);
    footer::render(app, frame, foot, true);
    // The "attachments" section (M4) sits on the footer.
    let shelf = crate::attach::catalog::area(app, area, foot, HEADER_ROWS);
    crate::attach::catalog::render(app, frame, shelf);
    let list = list_area(area, Rect { y: shelf.y, height: shelf.height + foot.height, ..foot });
    let inner = Rect { x: list.x + 1, width: list.width - 2, ..list };
    let message = |frame: &mut Frame, text: &str, style: Style| {
        frame.render_widget(Paragraph::new(text.to_owned()).style(style).wrap(Wrap { trim: true }), inner);
    };

    if app.shell.view == View::Hnotes {
        let label = Span::styled(" handwritten", muted.add_modifier(Modifier::BOLD));
        frame.render_widget(Line::from(label), Rect { height: 1, ..area });
        if list.height > 0 {
            message(frame, HNOTES_PLACEHOLDER, muted);
        }
        return;
    }

    // The strip: the sort menu and "+" at the right edge.
    let accent = panel.fg(theme.accent).add_modifier(Modifier::BOLD);
    let buffer = frame.buffer_mut();
    buffer.set_string(area.right() - 5, area.y, SORT_MARK, muted);
    buffer.set_string(area.right() - 2, area.y, "+", accent);
    // The section tabs.
    if area.height > 1 {
        for (section, x, width, label) in section_cells(app, area) {
            if x + width > area.right() {
                break;
            }
            let style = if section == app.explorer.section {
                panel.add_modifier(Modifier::BOLD | Modifier::UNDERLINED)
            } else {
                muted
            };
            buffer.set_string(x, area.y + 1, label, style);
        }
    }

    if let Some(error) = app.shell.load_error.clone().filter(|_| !app.loaded) {
        // S7: the list could not be read. The error, and a way to try again.
        if list.height > 0 {
            message(frame, &format!("{error}\n\n[ {TRY_AGAIN} ]"), panel.fg(theme.danger));
        }
        return;
    }
    let count = app.explorer.rows.len();
    if count == 0 {
        if app.loaded && list.height > 0 {
            let text = match app.explorer.section {
                Section::Notes => EMPTY,
                Section::Bookmarks => EMPTY_BOOKMARKS,
                Section::Trash => EMPTY_TRASH,
            };
            message(frame, text, muted);
        }
        return;
    }

    let trash = app.explorer.section == Section::Trash;
    let open_id = [&app.note, &app.shell.other]
        .into_iter()
        .flatten()
        .map(|open| open.id.as_str())
        .find(|id| app.shell.workspace.active.as_deref() == Some(*id))
        .map(str::to_owned);
    let width = usize::from(list.width);
    for (line, index) in (app.explorer.offset..count).take(usize::from(list.height)).enumerate() {
        let is_cursor = index == app.explorer.selected;
        let at = Rect { y: list.y + line as u16, height: 1, ..list };
        let note = match &app.explorer.rows[index] {
            Row::Group { label, count, open, .. } => {
                let base = if focused && is_cursor { muted.bg(theme.hover) } else { muted };
                let arrow = if *open { "▾" } else { "▸" };
                let count = plural(*count, "note");
                let label = fit(label, width.saturating_sub(4 + count.width() + 1));
                let gap = width.saturating_sub(3 + label.width() + count.width() + 1);
                let line = Line::from(vec![
                    Span::styled(format!(" {arrow} "), base),
                    Span::styled(label, base.add_modifier(Modifier::BOLD)),
                    Span::styled(" ".repeat(gap), base),
                    Span::styled(count, base),
                    Span::styled(" ", base),
                ]);
                frame.render_widget(line, at);
                continue;
            }
            Row::Note(place) => match source(app).get(*place) {
                Some(note) => note,
                None => continue,
            },
        };
        let is_open = !trash && open_id.as_deref() == Some(note.id.as_str());
        // The highlighted row is where the keyboard is while the list has the focus, the open note otherwise.
        let highlighted = if focused { is_cursor } else { is_open };
        let base = if highlighted { panel.bg(theme.hover) } else { panel };

        let mut marks = String::new();
        if trash {
            marks = format!("{RESTORE_MARK} {DELETE_MARK}");
        } else {
            if note.is_bookmarked {
                marks.push_str(BOOKMARK_MARK);
            }
            if note.is_public {
                marks.push_str(PUBLIC_MARK);
            }
        }
        let marks_width = if marks.is_empty() { 0 } else { marks.width() + 1 };
        let title = if note.title.is_empty() { "untitled" } else { note.title.as_str() };
        let title = fit(title, width.saturating_sub(2 + marks_width + 1));
        let gap = width.saturating_sub(2 + title.width() + marks_width + 1);
        let bar = if is_open { Span::styled("▎", base.fg(theme.accent)) } else { Span::styled(" ", base) };
        let title_style = if is_open { base.add_modifier(Modifier::BOLD) } else { base };
        let line = Line::from(vec![
            bar,
            Span::styled(" ", base),
            Span::styled(title, title_style),
            Span::styled(" ".repeat(gap + usize::from(marks_width > 0)), base),
            Span::styled(marks, base.fg(theme.muted)),
            Span::styled(" ", base),
        ]);
        frame.render_widget(line, at);
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    let foot = footer::area(app, area, HEADER_ROWS);
    let shelf = crate::attach::catalog::area(app, area, foot, HEADER_ROWS);
    if shelf.contains(at) {
        return crate::attach::catalog::mouse(app, event, shelf);
    }
    let list = list_area(area, Rect { y: shelf.y, height: shelf.height + foot.height, ..foot });
    let count = app.explorer.rows.len();
    let notes_view = app.shell.view != View::Hnotes;
    let row_at = |app: &App| {
        let index = app.explorer.offset + usize::from(at.y.saturating_sub(list.y));
        (list.contains(at) && index < count).then_some(index)
    };
    match event.kind {
        MouseEventKind::ScrollDown => {
            let rows = usize::from(list.height);
            app.explorer.offset = (app.explorer.offset + WHEEL_ROWS).min(count.saturating_sub(rows));
        }
        MouseEventKind::ScrollUp => app.explorer.offset = app.explorer.offset.saturating_sub(WHEEL_ROWS),
        MouseEventKind::Down(MouseButton::Right) if notes_view => {
            app.set_focus(EXPLORER);
            if let Some(index) = row_at(app)
                && matches!(app.explorer.rows[index], Row::Note(_))
            {
                app.explorer.selected = index;
                open_row_menu(app, Some((at.x, at.y + 1)));
            }
        }
        MouseEventKind::Down(MouseButton::Left) => {
            if foot.contains(at) {
                return footer::click(app, at, foot, true);
            }
            if !notes_view {
                app.set_focus(EXPLORER);
                return Vec::new();
            }
            if at.y == area.y && at.x + 3 >= area.right() {
                return app.run_command("note.new");
            }
            if at.y == area.y && at.x + 6 >= area.right() {
                app.set_focus(EXPLORER);
                open_sort_menu(app);
                return Vec::new();
            }
            if at.y == area.y + 1 {
                let hit = section_cells(app, area)
                    .into_iter()
                    .find(|(_, x, width, _)| at.x >= *x && at.x < x + width);
                if let Some((section, ..)) = hit {
                    set_section(app, section);
                }
                app.set_focus(EXPLORER);
                return Vec::new();
            }
            if app.shell.load_error.is_some() && !app.loaded && list.contains(at) {
                return vec![Command::Store(StoreRequest::Load)];
            }
            if let Some(index) = row_at(app) {
                app.explorer.selected = index;
                if app.explorer.section == Section::Trash {
                    // The row's two buttons: restore, delete forever.
                    app.set_focus(EXPLORER);
                    let Some(id) = note_at(app, index).map(|note| note.id.clone()) else { return Vec::new() };
                    if at.x + 4 == list.right() {
                        return vec![Command::Store(StoreRequest::Restore { id })];
                    }
                    if at.x + 2 == list.right() {
                        return vec![Command::Store(StoreRequest::DeleteForever { id })];
                    }
                    return Vec::new();
                }
                if matches!(app.explorer.rows[index], Row::Group { .. }) {
                    app.set_focus(EXPLORER);
                }
                return activate(app);
            }
            app.set_focus(EXPLORER);
        }
        _ => {}
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(title: &str, bookmarked: bool, created: &str, updated: &str) -> Note {
        Note {
            id: title.to_owned(),
            title: title.to_owned(),
            content: String::new(),
            is_bookmarked: bookmarked,
            is_public: false,
            created_at: created.to_owned(),
            updated_at: updated.to_owned(),
        }
    }

    #[test]
    fn bookmarked_first_then_the_chosen_sort() {
        let notes = [
            note("beta", false, "2026-01-03", "2026-02-01"),
            note("Alpha", false, "2026-01-01", "2026-02-03"),
            note("gamma", true, "2026-01-02", "2026-02-02"),
        ];
        let titles =
            |sort| order(&notes, sort).into_iter().map(|i| notes[i].title.as_str()).collect::<Vec<_>>();
        assert_eq!(titles(Sort::Updated), ["gamma", "Alpha", "beta"]);
        assert_eq!(titles(Sort::Created), ["gamma", "beta", "Alpha"]);
        assert_eq!(titles(Sort::Title), ["gamma", "Alpha", "beta"]);
        assert_eq!(Sort::from_setting(Some("title")), Sort::Title);
        assert_eq!(Sort::from_setting(None), Sort::Updated);
        assert_eq!(Sort::from_setting(Some("nonsense")), Sort::Updated);
        for sort in [Sort::Updated, Sort::Created, Sort::Title] {
            assert_eq!(Sort::from_setting(Some(sort.setting())), sort);
        }
    }

    #[test]
    fn a_held_list_keeps_its_order_and_puts_new_rows_first() {
        let ids = |list: &[&str]| list.iter().map(|id| (*id).to_owned()).collect::<Vec<_>>();
        // `b` was edited and would sort first; `d` is new; `c` is gone.
        let held = ids(&["a", "b", "c"]);
        assert_eq!(held_order(ids(&["b", "d", "a"]), &held), ids(&["d", "a", "b"]));
        assert_eq!(held_order(ids(&["a", "b", "c"]), &held), held);
        assert_eq!(held_order(Vec::new(), &held), Vec::<String>::new());
    }

    #[test]
    fn the_selection_stays_in_range_and_in_view() {
        let mut state = State::default();
        state.step(isize::MAX, 10);
        assert_eq!(state.selected, 9);
        state.reveal(4, 10);
        assert_eq!(state.offset, 6);
        state.step(isize::MIN, 10);
        state.reveal(4, 10);
        assert_eq!((state.selected, state.offset), (0, 0));
        state.step(1, 0);
        assert_eq!(state.selected, 0);
    }
}
