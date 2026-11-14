//! The explorer's handwritten view (H1) — `HnoteList.svelte` in the desktop's pane layout:
//! the sort menu on the strip, the "handwritten / bookmarks / search" tabs, the search field,
//! date groups, rows with their bookmark mark, the error with "try again", the empty states,
//! and the footer with the sync pill. Bookmarked notes come first, then the
//! `twozero.hnotes.sort` order. The explorer screen hands its drawing, pointer and list keys
//! here while the ribbon's view is "handwritten".

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Paragraph, Wrap};
use raven_core::date_groups::{group_by_date, plural};
use raven_net::remote::Hnote;
use unicode_width::UnicodeWidthStr;

use super::{Row, Section};
use crate::app::App;
use crate::event::Command;
use crate::screens::explorer::{BOOKMARK_MARK, HEADER_ROWS, SORT_MARK, Sort, TRY_AGAIN};
use crate::screens::{EXPLORER, HNOTE_SEARCH, fit, footer};
use crate::shell::{self, MenuKind};

pub const EMPTY: &str = "no handwritten notes yet. create one on your ipad.";
pub const EMPTY_BOOKMARKS: &str = "bookmark a handwritten note to see it here.";
pub const EMPTY_SEARCH: &str = "no handwritten notes match that search.";
pub const LOADING: &str = "loading handwritten notes…";
pub const LOAD_FAILED: &str = "could not load handwritten notes.";
pub const SEARCH_PLACEHOLDER: &str = "search handwritten notes";
pub const SEARCH_MARK: &str = "⌕";
pub const CLEAR_MARK: &str = "×";
const WHEEL_ROWS: usize = 3;

/// The order of the list: indexes into the listed answer (`visible` in `HnoteList.svelte`).
pub fn order(hnotes: &[Hnote], sort: Sort, section: Section, query: &str) -> Vec<usize> {
    let query = query.trim().to_lowercase();
    let mut order: Vec<usize> = (0..hnotes.len())
        .filter(|&at| {
            let h = &hnotes[at];
            (section != Section::Bookmarks || h.is_pinned)
                && (section != Section::Search || h.label().to_lowercase().contains(&query))
        })
        .collect();
    order.sort_by(|&a, &b| {
        let (a, b) = (&hnotes[a], &hnotes[b]);
        b.is_pinned.cmp(&a.is_pinned).then_with(|| match sort {
            Sort::Title => {
                let title = |h: &Hnote| h.title.clone().unwrap_or_default().to_lowercase();
                title(a).cmp(&title(b))
            }
            Sort::Created => b.created_at.cmp(&a.created_at),
            Sort::Updated => b.updated_at.cmp(&a.updated_at),
        })
    });
    order
}

/// Builds the rows again; the selection stays on `keep` (an id) or on the note it was on.
pub fn rebuild(app: &mut App, keep: Option<&str>) {
    let keep = keep.map(str::to_owned).or_else(|| app.hnotes.at(app.hnotes.selected).map(|h| h.id.clone()));
    let state = &app.hnotes;
    let hnotes = state.listed();
    let order = order(hnotes, state.sort, state.section, &state.query);
    // `grouped`: the pane's handwritten tab, sorted by a time.
    let rows: Vec<Row> = if state.section == Section::Files && state.sort != Sort::Title {
        let clock = app.shell.clock;
        let now = clock.wall_base + app.now as i64;
        let items = order.iter().map(|&at| (at, &hnotes[at]));
        fn updated<'a>(item: &'a (usize, &Hnote)) -> &'a str {
            &item.1.updated_at
        }
        fn created<'a>(item: &'a (usize, &Hnote)) -> &'a str {
            &item.1.created_at
        }
        let groups = if state.sort == Sort::Created {
            group_by_date(items, created, now, &clock.zone)
        } else {
            group_by_date(items, updated, now, &clock.zone)
        };
        let mut rows = Vec::new();
        for group in groups {
            let open = !state.collapsed.contains(&group.key);
            rows.push(Row::Group { key: group.key, label: group.label, count: group.items.len(), open });
            if open {
                rows.extend(group.items.into_iter().map(|(at, _)| Row::Hnote(at)));
            }
        }
        rows
    } else {
        order.into_iter().map(Row::Hnote).collect()
    };
    let at = keep.and_then(|id| {
        rows.iter()
            .position(|row| matches!(row, Row::Hnote(at) if hnotes.get(*at).is_some_and(|h| h.id == id)))
    });
    let first = rows.iter().position(|row| matches!(row, Row::Hnote(_)));
    let state = &mut app.hnotes;
    state.rows = rows;
    state.selected = at.or(first).unwrap_or(0).min(state.rows.len().saturating_sub(1));
}

pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    let count = app.hnotes.rows.len();
    let last = count.saturating_sub(1) as isize;
    app.hnotes.selected = (app.hnotes.selected as isize).saturating_add(by).clamp(0, last.max(0)) as usize;
    app.hnotes.follow = true;
    Vec::new()
}

pub fn page(app: &mut App, direction: isize) -> Vec<Command> {
    let rows = list_rows(app).max(2) as isize;
    step(app, direction * (rows - 1))
}

/// Enter: a note opens as a tab, a heading folds, the error view tries again.
pub fn activate(app: &mut App) -> Vec<Command> {
    if !app.hnotes.loaded() && app.hnotes.error.is_some() {
        return super::refetch_list(app);
    }
    let row = app.hnotes.selected;
    match app.hnotes.rows.get(row).cloned() {
        Some(Row::Group { key, .. }) => {
            if !app.hnotes.collapsed.remove(&key) {
                app.hnotes.collapsed.insert(key);
            }
            rebuild(app, None);
            Vec::new()
        }
        Some(Row::Hnote(_)) => match app.hnotes.at(row).map(|h| h.id.clone()) {
            Some(id) => super::open(app, &id),
            None => Vec::new(),
        },
        None => Vec::new(),
    }
}

/// Tab / Shift-Tab: handwritten, bookmarks, search, around the ends. The search tab puts the
/// keyboard in its field, as the desktop focuses its input.
pub fn section(app: &mut App, by: isize) -> Vec<Command> {
    let all = Section::ALL;
    let at = all.iter().position(|section| *section == app.hnotes.section).unwrap_or(0) as isize;
    set_section(app, all[(at + by).rem_euclid(all.len() as isize) as usize]);
    Vec::new()
}

pub fn set_section(app: &mut App, section: Section) {
    app.hnotes.section = section;
    app.hnotes.selected = 0;
    app.hnotes.offset = 0;
    rebuild(app, None);
    if section == Section::Search {
        app.set_focus(HNOTE_SEARCH);
    } else if app.focus == HNOTE_SEARCH {
        app.set_focus(EXPLORER);
    }
}

pub fn sort_menu(app: &mut App) -> Vec<Command> {
    let Some(area) = app.layout().explorer else { return Vec::new() };
    shell::menu::open(app, MenuKind::HnoteSort, (area.right().saturating_sub(8), area.y + 1));
    Vec::new()
}

/// `m` or a right click: the row's actions ("bookmark" / "remove bookmark").
pub fn row_menu(app: &mut App, at: Option<(u16, u16)>) -> Vec<Command> {
    let Some(hnote) = app.hnotes.at(app.hnotes.selected) else { return Vec::new() };
    let id = hnote.id.clone();
    let at = at.unwrap_or_else(|| {
        let area = app.layout().explorer.unwrap_or_default();
        let row = app.hnotes.selected.saturating_sub(app.hnotes.offset) as u16;
        (area.x + 3, (list_area(app, area).y + row + 1).min(area.bottom()))
    });
    shell::menu::open(app, MenuKind::HnoteRow { id }, at);
    Vec::new()
}

// --- the search field ----------------------------------------------------------------------------

/// Typed text goes into the search field.
pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    app.hnotes.query.extend(text.chars().filter(|c| !c.is_control()));
    rebuild(app, None);
    Vec::new()
}

pub fn erase(app: &mut App) -> Vec<Command> {
    app.hnotes.query.pop();
    rebuild(app, None);
    Vec::new()
}

/// Esc in the field: an empty field goes back to the list's first tab; otherwise the keyboard
/// goes to the list.
pub fn leave_field(app: &mut App) -> Vec<Command> {
    app.set_focus(EXPLORER);
    Vec::new()
}

// --- drawing -------------------------------------------------------------------------------------

/// Rows above the list: the strip, the tabs, and the search field in the search tab.
fn header_rows(app: &App) -> u16 {
    HEADER_ROWS + u16::from(app.hnotes.section == Section::Search)
}

fn list_area(app: &App, area: Rect) -> Rect {
    let foot = footer::area(app, area, HEADER_ROWS);
    let top = header_rows(app).min(area.height);
    Rect { y: area.y + top, height: foot.y.saturating_sub(area.y + top), ..area }
}

/// How many rows the list shows at once.
pub fn list_rows(app: &App) -> usize {
    app.layout().explorer.map_or(0, |area| usize::from(list_area(app, area).height))
}

/// The tabs on the header's second row: each with its first column, width and label. When
/// they do not fit, the first one is cut short with an ellipsis, as the desktop's CSS does
/// (`.has-search > [role=tab]:first-child`), so "search" always shows.
fn section_cells(area: Rect) -> Vec<(Section, u16, u16, String)> {
    let total: usize = Section::ALL.iter().map(|section| section.label().width()).sum();
    let room = usize::from(area.width.saturating_sub(2));
    let gap = if total + 2 * 2 <= room { 2 } else { 1 };
    let others: usize = Section::ALL[1..].iter().map(|section| section.label().width() + gap).sum();
    let mut x = area.x + 1;
    Section::ALL
        .iter()
        .map(|&section| {
            let label = if section == Section::Files {
                fit(section.label(), room.saturating_sub(others).max(2))
            } else {
                section.label().to_owned()
            };
            let width = label.width() as u16;
            let cell = (section, x, width, label);
            x += width + gap as u16;
            cell
        })
        .collect()
}

pub fn render(app: &mut App, frame: &mut Frame, area: Rect) {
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
    let list = list_area(app, area);
    let inner = Rect { x: list.x + 1, width: list.width.saturating_sub(2), ..list };
    let buffer = frame.buffer_mut();
    buffer.set_string(area.right() - 2, area.y, SORT_MARK, muted);
    if area.height > 1 {
        for (section, x, width, label) in section_cells(area) {
            if x + width > area.right() {
                break;
            }
            let style = if section == app.hnotes.section {
                panel.add_modifier(Modifier::BOLD | Modifier::UNDERLINED)
            } else {
                muted
            };
            buffer.set_string(x, area.y + 1, label, style);
        }
    }
    if app.hnotes.section == Section::Search && area.height > 2 {
        let y = area.y + 2;
        let field = Rect { x: area.x + 1, y, width: area.width.saturating_sub(2), height: 1 };
        let typing = app.focus == HNOTE_SEARCH;
        buffer.set_style(field, panel.bg(theme.bg));
        buffer.set_string(field.x, y, SEARCH_MARK, muted.bg(theme.bg));
        let room = usize::from(field.width.saturating_sub(4));
        let query = &app.hnotes.query;
        if query.is_empty() {
            buffer.set_string(field.x + 2, y, fit(SEARCH_PLACEHOLDER, room), muted.bg(theme.bg));
        } else {
            let mut tail = query.as_str();
            while tail.width() > room {
                let mut chars = tail.chars();
                chars.next();
                tail = chars.as_str();
            }
            buffer.set_string(field.x + 2, y, tail, panel.bg(theme.bg));
            buffer.set_string(field.right() - 1, y, CLEAR_MARK, muted.bg(theme.bg));
        }
        if typing {
            let x = field.x + 2 + query.width().min(room) as u16;
            frame.set_cursor_position((x, y));
        }
    }
    let message = |frame: &mut Frame, text: &str, style: Style| {
        frame.render_widget(Paragraph::new(text.to_owned()).style(style).wrap(Wrap { trim: true }), inner);
    };
    let state = &app.hnotes;
    if !state.loaded() {
        if list.height > 0 {
            match &state.error {
                Some(error) => {
                    let why = if error.token_rejected {
                        "api token rejected · check settings".to_owned()
                    } else {
                        format!("{LOAD_FAILED} {}", error.message)
                    };
                    message(frame, &format!("{why}\n\n[ {TRY_AGAIN} ]"), panel.fg(theme.danger));
                }
                None => message(frame, LOADING, muted),
            }
        }
        return;
    }
    let count = state.rows.len();
    if count == 0 {
        if list.height > 0 {
            let text = match state.section {
                Section::Bookmarks => EMPTY_BOOKMARKS,
                Section::Search => EMPTY_SEARCH,
                Section::Files => EMPTY,
            };
            message(frame, text, muted);
        }
        return;
    }
    // Keep the selection in view when it moved.
    let shown = usize::from(list.height);
    let state = &mut app.hnotes;
    if std::mem::take(&mut state.follow) && shown > 0 {
        if state.selected < state.offset {
            state.offset = state.selected;
        } else if state.selected >= state.offset + shown {
            state.offset = state.selected + 1 - shown;
        }
    }
    state.offset = state.offset.min(count.saturating_sub(shown));
    let open = super::shown_id(app);
    let state = &app.hnotes;
    let width = usize::from(list.width);
    for (line, index) in (state.offset..count).take(shown).enumerate() {
        let at = Rect { y: list.y + line as u16, height: 1, ..list };
        let is_cursor = index == state.selected;
        match &state.rows[index] {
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
            }
            Row::Hnote(place) => {
                let Some(hnote) = state.listed().get(*place) else { continue };
                let is_open = open.as_deref() == Some(hnote.id.as_str());
                let highlighted = if focused { is_cursor } else { is_open };
                let base = if highlighted { panel.bg(theme.hover) } else { panel };
                let marks = if hnote.is_pinned { BOOKMARK_MARK } else { "" };
                let marks_width = if marks.is_empty() { 0 } else { marks.width() + 1 };
                let title = fit(hnote.label(), width.saturating_sub(2 + marks_width + 1));
                let gap = width.saturating_sub(2 + title.width() + marks_width + 1);
                let bar = if is_open {
                    Span::styled("▎", base.fg(theme.accent))
                } else {
                    Span::styled(" ", base)
                };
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
    }
}

pub fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    let foot = footer::area(app, area, HEADER_ROWS);
    let list = list_area(app, area);
    let count = app.hnotes.rows.len();
    let row_at = |app: &App| {
        let index = app.hnotes.offset + usize::from(at.y.saturating_sub(list.y));
        (list.contains(at) && index < count).then_some(index)
    };
    match event.kind {
        MouseEventKind::ScrollDown => {
            let rows = usize::from(list.height);
            app.hnotes.offset = (app.hnotes.offset + WHEEL_ROWS).min(count.saturating_sub(rows));
        }
        MouseEventKind::ScrollUp => app.hnotes.offset = app.hnotes.offset.saturating_sub(WHEEL_ROWS),
        MouseEventKind::Down(MouseButton::Right) => {
            app.set_focus(EXPLORER);
            if let Some(index) = row_at(app)
                && matches!(app.hnotes.rows[index], Row::Hnote(_))
            {
                app.hnotes.selected = index;
                return row_menu(app, Some((at.x, at.y + 1)));
            }
        }
        MouseEventKind::Down(MouseButton::Left) => {
            if foot.contains(at) {
                return footer::click(app, at, foot, true);
            }
            if at.y == area.y && at.x + 3 >= area.right() {
                app.set_focus(EXPLORER);
                return sort_menu(app);
            }
            if at.y == area.y + 1 {
                let hit =
                    section_cells(area).into_iter().find(|(_, x, width, _)| at.x >= *x && at.x < x + width);
                app.set_focus(EXPLORER);
                if let Some((section, ..)) = hit {
                    set_section(app, section);
                }
                return Vec::new();
            }
            if app.hnotes.section == Section::Search && at.y == area.y + 2 {
                // The field: `×` clears it, anywhere else puts the keyboard in it.
                if at.x + 2 == area.right() && !app.hnotes.query.is_empty() {
                    app.hnotes.query.clear();
                    rebuild(app, None);
                }
                app.set_focus(HNOTE_SEARCH);
                return Vec::new();
            }
            app.set_focus(EXPLORER);
            if !app.hnotes.loaded() && app.hnotes.error.is_some() && list.contains(at) {
                return super::refetch_list(app);
            }
            if let Some(index) = row_at(app) {
                app.hnotes.selected = index;
                return activate(app);
            }
        }
        _ => {}
    }
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hnote(id: &str, title: Option<&str>, pinned: bool, created: &str, updated: &str) -> Hnote {
        Hnote {
            id: id.into(),
            title: title.map(str::to_owned),
            preview_url: None,
            is_pinned: pinned,
            layout: "pages".into(),
            created_at: created.into(),
            updated_at: updated.into(),
        }
    }

    /// `visible` of `HnoteList.svelte`: bookmarks first, then the sort; the bookmarks tab only
    /// bookmarks; search by the shown title, `untitled` included.
    #[test]
    fn the_order_and_filters_are_the_desktops() {
        let list = [
            hnote("a", Some("Whiteboard"), false, "2026-09-01", "2026-09-03"),
            hnote("b", None, false, "2026-09-02", "2026-09-04"),
            hnote("c", Some("alpha"), true, "2026-08-01", "2026-08-02"),
        ];
        let ids = |sort, section, query| {
            order(&list, sort, section, query).into_iter().map(|at| list[at].id.as_str()).collect::<Vec<_>>()
        };
        assert_eq!(ids(Sort::Updated, Section::Files, ""), ["c", "b", "a"]);
        assert_eq!(ids(Sort::Created, Section::Files, ""), ["c", "b", "a"]);
        assert_eq!(ids(Sort::Title, Section::Files, ""), ["c", "b", "a"]);
        assert_eq!(ids(Sort::Updated, Section::Bookmarks, ""), ["c"]);
        assert_eq!(ids(Sort::Updated, Section::Search, " WHITE "), ["a"]);
        assert_eq!(ids(Sort::Updated, Section::Search, "untitled"), ["b"]);
        assert!(ids(Sort::Updated, Section::Search, "Text notebook").is_empty());
    }
}
