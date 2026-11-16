//! The list page (v2 §1.2): the root page, the sidebar of v1 as a whole page. `Tab` toggles
//! **notes** (local, editable) and **hnotes** (the server's mirror, view only); `:trash` lists the
//! trashed notes. Always newest first by `updated_at`, no sort menu. Notes and hnotes fold
//! under the desktop's date groups (owner 2026-11-16; `shared/notesEngine/src/dateGroups.ts` as
//! `raven_core::date_groups`: today, yesterday, this week, last week, this month, a month of the
//! past year, a year), each with its header row (`today · 3 notes`) that the keys step over. The row
//! the editor just came back from stays put while a page is over the list and after (v1 X9's
//! held order) until the list is opened fresh (`Tab`, a search, `:trash`, a relaunch).
//!
//! `/` filters as you type: notes through the ported `searchNotes` on the index thread (full
//! text, `tag:` `path:` `task:`), hnotes and the trash on their titles. Right of each row the
//! time (`14:02`, `yesterday`, `mon`, `nov 9`) and, from 100 columns, the note's first tags.

use std::collections::{HashMap, HashSet};

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::Note;
use raven_core::icons::Icon;
use raven_core::time::{local_date, parse_iso};
use raven_net::remote::Hnote;
use unicode_width::UnicodeWidthStr;

use super::{LIST, ScreenSpec, fit, no_text};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::keymap::Context;
use crate::shell::{Confirm, toast};

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: LIST, context: Some(Context::List), render, mouse, text: no_text };

/// Rows above the list: the header, then a rule.
pub const HEADER_ROWS: u16 = 2;
/// The column the tags start in, and the width they need to be shown at all.
const TAGS_COLUMN: u16 = 46;
const TAGS_FROM_WIDTH: u16 = 100;
const WHEEL_ROWS: usize = 3;
const DOUBLE_CLICK_MS: u64 = 400;
pub const NAME: &str = "raven";
pub const SELECTED_MARK: &str = "▌";
/// Before a handwritten note's title (`raven_core::icons::Icon::Handwritten`).
pub fn hnote_mark() -> &'static str {
    raven_core::icons::Icon::Handwritten.glyph()
}
pub const EMPTY: &str = "no notes yet. press A to write one.";
pub const EMPTY_HNOTES: &str = "no handwritten notes yet. they are written on the ipad (ravenh).";
pub const EMPTY_TRASH: &str = "nothing in trash.";
pub const LOADING_HNOTES: &str = "loading handwritten notes…";
pub const TRY_AGAIN: &str = "press enter to try again";
pub const MOVED_TO_TRASH: &str = "moved to trash · u to undo";

/// What the list shows.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum ListMode {
    #[default]
    Notes,
    Hnotes,
    /// `:trash`: the trashed notes. Enter restores, `dd` deletes forever, `q` / `Esc` back.
    Trash,
}

impl ListMode {
    pub const fn label(self) -> &'static str {
        match self {
            ListMode::Notes => "notes",
            ListMode::Hnotes => "hnotes",
            ListMode::Trash => "trash",
        }
    }
}

/// Where `zz` / `zt` / `zb` put the selected row.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Scroll {
    Center,
    Top,
    Bottom,
}

/// A line of the list on screen: a date group's header, or row `n` of [`State::rows`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Line {
    /// `key` names the group for folding (`date_groups::Bucket::key`); a folded group shows its
    /// header alone, and the header is then a row of its own (the keyboard can land on it).
    Group {
        label: String,
        count: usize,
        key: String,
        folded: bool,
    },
    Row(usize),
}

/// Rows from here on are folded groups' headers, not notes: `HEADER_ROW + n` is the `n`-th
/// group of the list. No source has this many items, so `note_at` finds none there.
pub const HEADER_ROW: usize = usize::MAX / 2;

#[derive(Clone, Debug, Default)]
pub struct State {
    pub mode: ListMode,
    /// The rows: positions in the mode's source (`App::notes`, the hnotes, the trash).
    pub rows: Vec<usize>,
    /// What is drawn: the rows with their date groups' headers between them (notes and hnotes;
    /// the trash has none). Empty means the rows alone.
    pub lines: Vec<Line>,
    /// The line each row is on.
    line_of: Vec<usize>,
    /// The row the keyboard is on.
    pub selected: usize,
    /// The first line shown.
    pub offset: usize,
    /// The selection moved since the last frame, so the next one scrolls it into view. Unset,
    /// the wheel is free to scroll the selection out of sight.
    pub follow: bool,
    /// `/`: what the rows are filtered by (empty: nothing).
    pub filter: String,
    /// Rows keep their order while this is set (a page is over the list, or was).
    pub hold: bool,
    held: Option<Vec<String>>,
    /// The id each mode was on, for when it is shown again.
    remembered: HashMap<ListMode, String>,
    /// Notes `dd` moved to the trash, newest last: `u` brings them back.
    pub trashed: Vec<String>,
    /// The last press on a row, for a double click.
    last_click: Option<(u64, usize)>,
    /// `gr` in the editor (v2 V5): only the notes linking to this note (its id and title, and
    /// theirs); `q` / `Esc` go back to it.
    pub backlinks: Option<Backlinks>,
    /// The date groups folded (owner 2026-11-16: "they should also be collapsible"), by key;
    /// kept in `state.json` (`setting_keys::LIST_FOLDS`).
    pub folded: std::collections::BTreeSet<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Backlinks {
    pub id: String,
    pub title: String,
    pub sources: std::collections::HashSet<String>,
}

impl State {
    /// Moves the selection by `by` rows within `count`, saturating at both ends.
    pub fn step(&mut self, by: isize, count: usize) {
        let last = count.saturating_sub(1) as isize;
        self.selected = (self.selected as isize).saturating_add(by).clamp(0, last.max(0)) as usize;
        self.follow = true;
    }

    /// Puts the selection on `row` and has the list scroll to it.
    pub fn select(&mut self, row: usize) {
        self.selected = row;
        self.follow = true;
    }

    /// The line row `row` is drawn on.
    pub fn line_of(&self, row: usize) -> usize {
        self.line_of.get(row).copied().unwrap_or(row)
    }

    /// How many lines there are to draw.
    pub fn line_count(&self) -> usize {
        if self.lines.is_empty() { self.rows.len() } else { self.lines.len() }
    }

    /// What is on line `line`.
    pub fn line(&self, line: usize) -> Option<Line> {
        if self.lines.is_empty() {
            (line < self.rows.len()).then_some(Line::Row(line))
        } else {
            self.lines.get(line).cloned()
        }
    }

    /// Keeps the scroll offset within the lines shown `rows` at a time, scrolling just enough to
    /// show the selection if it moved (with its group's header when it is the group's first).
    pub fn reveal(&mut self, rows: usize) {
        if rows == 0 {
            return;
        }
        let count = self.line_count();
        if std::mem::take(&mut self.follow) {
            let line = self.line_of(self.selected);
            let header =
                line.checked_sub(1).filter(|above| matches!(self.line(*above), Some(Line::Group { .. })));
            let top = header.unwrap_or(line);
            if top < self.offset {
                self.offset = top;
            } else if line >= self.offset + rows {
                self.offset = line + 1 - rows;
            }
        }
        self.offset = self.offset.min(count.saturating_sub(rows));
    }

    /// `zz` / `zt` / `zb`.
    pub fn scroll_to(&mut self, to: Scroll, rows: usize) {
        self.follow = false;
        let line = self.line_of(self.selected);
        self.offset = match to {
            Scroll::Top => line,
            Scroll::Center => line.saturating_sub(rows / 2),
            Scroll::Bottom => (line + 1).saturating_sub(rows),
        };
    }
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

/// The note on a row of the notes or the trash.
pub fn note_at(app: &App, row: usize) -> Option<&Note> {
    let at = *app.list.rows.get(row)?;
    match app.list.mode {
        ListMode::Notes => app.notes.get(at),
        ListMode::Trash => app.shell.trash.get(at),
        ListMode::Hnotes => None,
    }
}

/// The handwritten note on a row of the hnotes.
pub fn hnote_at(app: &App, row: usize) -> Option<&Hnote> {
    if app.list.mode != ListMode::Hnotes {
        return None;
    }
    app.hnotes.listed().get(*app.list.rows.get(row)?)
}

/// The id of the selected row, whatever the mode. Read it before the mode's source is replaced:
/// rows are positions in the source.
pub fn selected_id(app: &App) -> Option<String> {
    id_at(app, app.list.selected)
}

/// The id on a row, whatever the mode.
fn id_at(app: &App, row: usize) -> Option<String> {
    match app.list.mode {
        ListMode::Hnotes => hnote_at(app, row).map(|h| h.id.clone()),
        _ => note_at(app, row).map(|note| note.id.clone()),
    }
}

/// The ids the notes search found, while `/` filters the notes.
fn search_hits(app: &App) -> Option<HashSet<String>> {
    if app.list.filter.trim().is_empty() || app.list.mode != ListMode::Notes {
        return None;
    }
    let answer = app.search.answer()?;
    Some(answer.found.iter().map(|hit| answer.index.note(hit.position).id.clone()).collect())
}

/// Builds the rows again from the mode's source, newest first. The selection stays on `keep`
/// (an id), or on the note it was on; `reveal` scrolls to it even when it did not move.
pub fn rebuild(app: &mut App, keep: Option<&str>, reveal: bool) {
    let was_empty = app.list.rows.is_empty();
    let keep = keep.map(str::to_owned).or_else(|| id_at(app, app.list.selected));
    let filter = app.list.filter.trim().to_lowercase();
    // (id, updated_at, title) of every candidate row, by its position in the source.
    let items: Vec<(usize, String, String, String)> = match app.list.mode {
        ListMode::Notes => app
            .notes
            .iter()
            .enumerate()
            .map(|(at, n)| (at, n.id.clone(), n.updated_at.clone(), n.title.clone()))
            .collect(),
        ListMode::Trash => app
            .shell
            .trash
            .iter()
            .enumerate()
            .map(|(at, n)| (at, n.id.clone(), n.updated_at.clone(), n.title.clone()))
            .collect(),
        ListMode::Hnotes => app
            .hnotes
            .listed()
            .iter()
            .enumerate()
            .map(|(at, h)| (at, h.id.clone(), h.updated_at.clone(), h.label().to_owned()))
            .collect(),
    };
    let hits = search_hits(app);
    let mut items: Vec<_> = items
        .into_iter()
        .filter(|(_, id, _, _)| match (&app.list.backlinks, app.list.mode) {
            (Some(backlinks), ListMode::Notes) => backlinks.sources.contains(id),
            _ => true,
        })
        .filter(|(_, id, _, title)| match (&hits, filter.is_empty()) {
            (_, true) => true,
            (Some(hits), false) => hits.contains(id),
            (None, false) => title.to_lowercase().contains(&filter),
        })
        .collect();
    // As `NotesList.svelte` sorts: bookmarked notes first, then newest first; the store's
    // order breaks a tie. (Date groups regroup this below, a bookmark leading its group.)
    let bookmarked =
        |at: usize| app.list.mode == ListMode::Notes && app.notes.get(at).is_some_and(|n| n.is_bookmarked);
    items.sort_by(|a, b| bookmarked(b.0).cmp(&bookmarked(a.0)).then_with(|| b.2.cmp(&a.2)));
    let mut order: Vec<usize> = items.iter().map(|item| item.0).collect();
    if app.list.hold && app.list.mode == ListMode::Notes && filter.is_empty() {
        let ids: Vec<String> = items.iter().map(|item| item.1.clone()).collect();
        let held = app.list.held.clone().unwrap_or_else(|| {
            app.list.rows.iter().filter_map(|&at| app.notes.get(at).map(|note| note.id.clone())).collect()
        });
        let place: HashMap<&str, usize> = items.iter().map(|item| (item.1.as_str(), item.0)).collect();
        order = held_order(ids, &held).iter().filter_map(|id| place.get(id.as_str()).copied()).collect();
        app.list.held = Some(held_order(items.iter().map(|item| item.1.clone()).collect(), &held));
    } else {
        app.list.held = None;
    }
    let (lines, line_of, order) = if app.list.mode == ListMode::Trash {
        (Vec::new(), Vec::new(), order)
    } else {
        // The current time of each row (`groupByDate` over `updatedAt`, held order or not):
        // the group a note is under is where its time puts it now.
        let times: HashMap<usize, &str> = items.iter().map(|item| (item.0, item.2.as_str())).collect();
        let now_ms = app.shell.clock.wall(app.now);
        let zone = app.shell.clock.zone;
        // A search shows its matches inside folded groups.
        let folds = if filter.is_empty() { Some(&app.list.folded) } else { None };
        group_lines(&order, |at| times.get(&at).copied().unwrap_or(""), now_ms, &zone, folds)
    };
    app.list.lines = lines;
    app.list.line_of = line_of;
    let id_of = |at: usize| items.iter().find(|item| item.0 == at).map(|item| item.1.as_str());
    let found = keep.as_deref().and_then(|id| order.iter().position(|&at| id_of(at) == Some(id)));
    app.list.rows = order;
    match found {
        Some(row) if reveal || row != app.list.selected => app.list.select(row),
        Some(_) => {}
        None if was_empty => app.list.selected = 0,
        None => {}
    }
    let count = app.list.rows.len();
    let selected = app.list.selected.min(count.saturating_sub(1));
    app.list.selected = selected;
}

/// The rows in `order` under their date groups' headers, as `groupByDate` folds a list: one
/// group per bucket, newest group first, the rows keeping their order inside it (owner
/// 2026-11-16: "the note grouping doesnt work" — a header was put wherever the group changed
/// between neighbours, so a held order, or a bookmark, made a group come twice). A group in
/// `folded` shows its header alone, as one row ([`HEADER_ROW`] + its index). Returns the lines,
/// the line of each row, and the rows in their new order.
pub fn group_lines<'a>(
    order: &[usize],
    time_of: impl Fn(usize) -> &'a str,
    now_ms: i64,
    zone: &dyn raven_core::time::Zone,
    folded: Option<&std::collections::BTreeSet<String>>,
) -> (Vec<Line>, Vec<usize>, Vec<usize>) {
    let timed: Vec<(usize, &str)> = order.iter().map(|&at| (at, time_of(at))).collect();
    let groups = raven_core::date_groups::group_by_date(timed, |item| item.1, now_ms, zone);
    let mut lines = Vec::with_capacity(order.len() + groups.len());
    let mut line_of = Vec::with_capacity(order.len());
    let mut rows = Vec::with_capacity(order.len());
    for (index, group) in groups.into_iter().enumerate() {
        let folded = folded.is_some_and(|folded| folded.contains(&group.key));
        let count = group.items.len();
        if folded {
            line_of.push(lines.len());
            rows.push(HEADER_ROW + index);
        }
        lines.push(Line::Group { label: group.label, count, key: group.key, folded });
        if folded {
            continue;
        }
        for (at, _) in group.items {
            line_of.push(lines.len());
            lines.push(Line::Row(rows.len()));
            rows.push(at);
        }
    }
    (lines, line_of, rows)
}

/// The key of the group row `row` is in (a note's group, or a folded group's header).
pub fn group_of(app: &App, row: usize) -> Option<String> {
    let line = app.list.line_of(row);
    app.list.lines[..=line.min(app.list.lines.len().saturating_sub(1))].iter().rev().find_map(|line| {
        match line {
            Line::Group { key, .. } => Some(key.clone()),
            Line::Row(_) => None,
        }
    })
}

/// Whether row `row` is a folded group's header.
pub fn is_header(app: &App, row: usize) -> bool {
    app.list.rows.get(row).is_some_and(|&at| at >= HEADER_ROW)
}

/// How a fold command changes the groups.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fold {
    Toggle,
    Close,
    Open,
    CloseAll,
    OpenAll,
}

/// `za` / `zc` / `zo` on the selected row's group, `zM` / `zR` on all of them, Enter on a
/// folded header, a click on a header. The selection stays on the group (its header when it
/// folds, its first note when it opens); the folds are kept in `state.json`.
pub fn fold(app: &mut App, how: Fold) -> Vec<Command> {
    if app.list.mode == ListMode::Trash || app.list.lines.is_empty() {
        return Vec::new();
    }
    let all: Vec<String> = app
        .list
        .lines
        .iter()
        .filter_map(|line| match line {
            Line::Group { key, .. } => Some(key.clone()),
            Line::Row(_) => None,
        })
        .collect();
    let group = group_of(app, app.list.selected);
    match (how, &group) {
        (Fold::CloseAll, _) => app.list.folded.extend(all),
        (Fold::OpenAll, _) => app.list.folded.clear(),
        (Fold::Toggle, Some(key)) if app.list.folded.contains(key) => drop(app.list.folded.remove(key)),
        (Fold::Toggle | Fold::Close, Some(key)) => drop(app.list.folded.insert(key.clone())),
        (Fold::Open, Some(key)) => drop(app.list.folded.remove(key)),
        _ => return Vec::new(),
    }
    // The rows move; the selection goes to its group's header or first note.
    rebuild(app, None, false);
    if let Some(key) = group {
        let target =
            (0..app.list.rows.len()).find(|&row| group_of(app, row).as_deref() == Some(key.as_str()));
        if let Some(row) = target {
            app.list.select(row);
        }
    }
    let keys: Vec<serde_json::Value> = app.list.folded.iter().cloned().map(serde_json::Value::from).collect();
    vec![Command::SaveSetting {
        key: raven_store::state::keys::LIST_FOLDS,
        value: serde_json::Value::Array(keys),
    }]
}

/// The folds `state.json` kept (`twozero.tui.listFolds`).
pub fn restore_folds(app: &mut App, saved: Option<&serde_json::Value>) {
    app.list.folded = saved
        .and_then(serde_json::Value::as_array)
        .map(|keys| keys.iter().filter_map(|key| key.as_str().map(str::to_owned)).collect())
        .unwrap_or_default();
    rebuild(app, None, false);
}

/// Holds the order (a page goes over the list) or lets it go (the list is opened fresh).
pub fn hold(app: &mut App, on: bool) {
    if app.list.hold == on {
        return;
    }
    app.list.hold = on;
    if !on {
        app.list.held = None;
    }
    rebuild(app, None, false);
}

/// Shows `mode`, on the row it was on last time.
pub fn set_mode(app: &mut App, mode: ListMode) {
    if app.list.mode == mode {
        return;
    }
    if let Some(id) = id_at(app, app.list.selected) {
        app.list.remembered.insert(app.list.mode, id);
    }
    app.list.mode = mode;
    app.list.backlinks = None;
    app.list.filter.clear();
    app.list.hold = false;
    app.list.held = None;
    app.list.rows.clear();
    app.list.selected = 0;
    app.list.offset = 0;
    let keep = app.list.remembered.get(&mode).cloned();
    rebuild(app, keep.as_deref(), true);
}

/// `Tab`: notes ↔ hnotes (the trash goes back to notes).
pub fn toggle(app: &mut App) -> Vec<Command> {
    let next = match app.list.mode {
        ListMode::Notes => ListMode::Hnotes,
        ListMode::Hnotes | ListMode::Trash => ListMode::Notes,
    };
    set_mode(app, next);
    if next == ListMode::Hnotes { crate::hnotes::ensure_list(app) } else { Vec::new() }
}

/// `/` typed something: the rows follow. Notes ask the index thread (the rows change when it
/// answers, `search_answered`); hnotes and the trash filter on their titles here.
pub fn set_filter(app: &mut App, text: &str) -> Vec<Command> {
    if app.list.filter == text {
        return Vec::new();
    }
    app.list.filter = text.to_owned();
    app.list.hold = false;
    app.list.held = None;
    let commands = if app.list.mode == ListMode::Notes && !text.trim().is_empty() {
        app.ask_search(text)
    } else {
        Vec::new()
    };
    rebuild(app, None, false);
    app.list.select(app.list.selected.min(app.list.rows.len().saturating_sub(1)));
    if !text.is_empty() {
        app.list.select(0);
    }
    commands
}

/// The index thread answered the notes search.
pub fn search_answered(app: &mut App) -> bool {
    if app.list.mode != ListMode::Notes || app.list.filter.trim().is_empty() {
        return false;
    }
    rebuild(app, None, false);
    app.list.select(0);
    true
}

/// Enter on the `/` row: the filter stays, the keyboard is back on the rows.
pub fn commit_filter(app: &mut App) {
    app.list.follow = true;
}

/// `{n}G` / `:{n}`: row `row`, the last if there are fewer.
pub fn go_to(app: &mut App, row: usize) {
    let last = app.list.rows.len().saturating_sub(1);
    app.list.select(row.min(last));
}

/// The list's area on screen when the list is the page on top.
fn area(app: &App) -> Option<Rect> {
    let layout = app.layout();
    (layout.content == LIST).then_some(layout.page)
}

fn rows_area(area: Rect) -> Rect {
    let top = HEADER_ROWS.min(area.height);
    Rect { y: area.y + top, height: area.height - top, ..area }
}

/// How many rows the list shows at once.
pub fn visible_rows(app: &App) -> usize {
    area(app).map_or(0, |area| usize::from(rows_area(area).height))
}

/// Enter / `l`: a note opens in the editor, an hnote in its viewer; in the trash the note
/// comes back. With the list unread, Enter reads it again.
pub fn activate(app: &mut App) -> Vec<Command> {
    if app.shell.load_error.is_some() && !app.loaded && app.list.mode == ListMode::Notes {
        return vec![Command::Store(StoreRequest::Load)];
    }
    let row = app.list.selected;
    // Enter on a folded group's header unfolds it.
    if is_header(app, row) {
        return fold(app, Fold::Open);
    }
    match app.list.mode {
        ListMode::Notes => match note_at(app, row).map(|note| note.id.clone()) {
            Some(id) => {
                app.list.backlinks = None;
                let commands = app.open_note(&id);
                rebuild(app, Some(&id), false);
                commands
            }
            None => Vec::new(),
        },
        ListMode::Hnotes => {
            if !app.hnotes.loaded() && app.hnotes.error.is_some() {
                return crate::hnotes::refetch_list(app);
            }
            match hnote_at(app, row).map(|h| h.id.clone()) {
                Some(id) => crate::hnotes::open(app, &id),
                None => Vec::new(),
            }
        }
        ListMode::Trash => match note_at(app, row).map(|note| (note.id.clone(), note.title.clone())) {
            Some((id, title)) => {
                toast::success(app, &format!("restored {}", shown_title(&title)));
                app.sync.local_write(app.now);
                vec![Command::Store(StoreRequest::Restore { id })]
            }
            None => Vec::new(),
        },
    }
}

/// `gr` in the editor (v2 §1.3): the list, showing only the notes that link to note `id`;
/// `q` or `Esc` there opens the note again.
pub fn show_backlinks(app: &mut App, id: &str) -> Vec<Command> {
    let sources: std::collections::HashSet<String> = app
        .index
        .references()
        .filter(|found| found.target.is_some_and(|target| target.id == id) && found.source.id != id)
        .map(|found| found.source.id.clone())
        .collect();
    if sources.is_empty() {
        toast::info(app, "no notes link here");
        return Vec::new();
    }
    let title =
        app.notes.iter().find(|note| note.id == id).map(|note| note.title.clone()).unwrap_or_default();
    let mut commands = Vec::new();
    while *crate::shell::top(app) != crate::shell::Page::List {
        commands.extend(crate::shell::back(app));
    }
    set_mode(app, ListMode::Notes);
    let count = sources.len();
    app.list.backlinks = Some(Backlinks { id: id.to_owned(), title: title.clone(), sources });
    app.list.filter.clear();
    rebuild(app, None, true);
    app.list.select(0);
    toast::info(app, &format!("{count} linking to {} · q back", shown_title(&title)));
    commands
}

/// Out of the backlinks list: the note they link to opens again.
pub fn leave_backlinks(app: &mut App) -> Vec<Command> {
    let Some(backlinks) = app.list.backlinks.take() else { return Vec::new() };
    rebuild(app, Some(&backlinks.id), true);
    app.open_note(&backlinks.id)
}

/// `u` on the list can bring this note back.
pub fn trashed(app: &mut App, id: &str) {
    app.list.trashed.push(id.to_owned());
    toast::info(app, MOVED_TO_TRASH);
}

/// `dd`: the note goes to the trash (`u` undoes it); in the trash it is deleted forever, after
/// a `y`.
pub fn trash_selected(app: &mut App) -> Vec<Command> {
    let row = app.list.selected;
    match app.list.mode {
        ListMode::Notes => {
            let Some(id) = note_at(app, row).map(|note| note.id.clone()) else { return Vec::new() };
            let commands = crate::shell::trash(app, &id);
            trashed(app, &id);
            app.sync.local_write(app.now);
            commands
        }
        ListMode::Trash => {
            if let Some(note) = note_at(app, row) {
                let (id, title) = (note.id.clone(), shown_title(&note.title));
                app.shell.confirm = Some(Confirm::DeleteForever { id, title });
            }
            Vec::new()
        }
        ListMode::Hnotes => {
            toast::info(app, "hnotes are view only");
            Vec::new()
        }
    }
}

/// `y` to a `y/n` question.
pub fn confirmed(app: &mut App, confirm: Confirm) -> Vec<Command> {
    match confirm {
        Confirm::DeleteForever { id, title } => {
            toast::success(app, &format!("deleted {title} forever"));
            vec![Command::Store(StoreRequest::DeleteForever { id })]
        }
        Confirm::Discard { .. } => crate::vim_editor::discard(app),
    }
}

/// `u`: the note `dd` trashed last comes back.
pub fn undo_trash(app: &mut App) -> Vec<Command> {
    let Some(id) = app.list.trashed.pop() else {
        toast::info(app, "nothing to undo");
        return Vec::new();
    };
    toast::success(app, "restored from trash");
    app.sync.local_write(app.now);
    if app.list.mode == ListMode::Notes {
        app.list.remembered.insert(ListMode::Notes, id.clone());
    }
    app.select_when_listed(&id);
    vec![Command::Store(StoreRequest::Restore { id })]
}

/// `yy`: `[[title]]` on the clipboard.
pub fn copy_link(app: &mut App) -> Vec<Command> {
    let title = match app.list.mode {
        ListMode::Hnotes => hnote_at(app, app.list.selected).map(|h| h.label().to_owned()),
        _ => note_at(app, app.list.selected).map(|note| note.title.clone()),
    };
    match title {
        Some(title) => {
            let link = format!("[[{}]]", shown_title(&title));
            toast::success(app, &format!("copied {link}"));
            vec![Command::Copy(link)]
        }
        None => Vec::new(),
    }
}

/// `q` / `ZZ`: quit; in the trash, back to the notes.
pub fn quit(app: &mut App) -> Vec<Command> {
    if app.list.backlinks.is_some() {
        return leave_backlinks(app);
    }
    if app.list.mode == ListMode::Trash {
        set_mode(app, ListMode::Notes);
        return Vec::new();
    }
    app.quit()
}

fn shown_title(title: &str) -> String {
    if title.is_empty() { "untitled".to_owned() } else { title.to_owned() }
}

// --- times -------------------------------------------------------------------------------------

const MONTHS: [&str; 12] =
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
const DAYS: [&str; 7] = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];
const DAY_MS: i64 = 86_400_000;

/// When a row last changed, as the right column says it: `14:02` today, `yesterday`, the day of
/// the week within the last six days, `nov 9` this year, `nov 9 2024` before.
pub fn when(iso: &str, now_ms: i64, zone: &dyn raven_core::time::Zone) -> String {
    let Some(at) = parse_iso(iso, zone) else { return String::new() };
    let local = |ms: i64| ms + zone.offset_ms(ms);
    let day = |ms: i64| local(ms).div_euclid(DAY_MS);
    let days_ago = day(now_ms) - day(at);
    let date = local_date(zone, at);
    if days_ago <= 0 {
        let minutes = local(at).rem_euclid(DAY_MS) / 60_000;
        return format!("{:02}:{:02}", minutes / 60, minutes % 60);
    }
    if days_ago == 1 {
        return "yesterday".to_owned();
    }
    if days_ago < 7 {
        return DAYS[date.weekday as usize].to_owned();
    }
    let month = MONTHS[(date.month - 1) as usize];
    if date.year == local_date(zone, now_ms).year {
        format!("{month} {}", date.day)
    } else {
        format!("{month} {} {}", date.day, date.year)
    }
}

// --- drawing -----------------------------------------------------------------------------------

/// Where the header's parts are, for a click.
struct Header {
    /// `(x, width, mode)` of each mode's label.
    labels: Vec<(u16, u16, ListMode)>,
    /// Where the sync text is, if shown.
    sync: Option<(u16, u16)>,
}

fn count_label(app: &App) -> String {
    let plural =
        |n: usize, one: &str, many: &str| if n == 1 { format!("1 {one}") } else { format!("{n} {many}") };
    let shown = app.list.rows.len();
    let (total, one, many) = match app.list.mode {
        ListMode::Notes => (app.notes.len(), "note", "notes"),
        ListMode::Hnotes => (app.hnotes.listed().len(), "hnote", "hnotes"),
        ListMode::Trash => (app.shell.trash.len(), "note in trash", "notes in trash"),
    };
    if app.list.filter.trim().is_empty() {
        plural(total, one, many)
    } else {
        format!("{shown} of {}", plural(total, one, many))
    }
}

fn header(app: &App, area: Rect, buffer: Option<&mut ratatui::buffer::Buffer>) -> Header {
    let theme = &app.theme;
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    let mut labels = Vec::new();
    let mut x = area.x + 1;
    let mut draws: Vec<(u16, String, Style)> = vec![(x, NAME.to_owned(), base.add_modifier(Modifier::BOLD))];
    x += NAME.len() as u16 + 3;
    let mut modes = vec![ListMode::Notes, ListMode::Hnotes];
    if app.list.mode == ListMode::Trash {
        modes.push(ListMode::Trash);
    }
    for mode in modes {
        let active = mode == app.list.mode;
        let text = if active { format!("[{}]", mode.label()) } else { mode.label().to_owned() };
        let style = if active { base.fg(theme.accent).add_modifier(Modifier::BOLD) } else { quiet };
        let width = text.width() as u16;
        labels.push((x, width, mode));
        draws.push((x, text, style));
        x += width + 2;
    }
    // Right: how many, and how sync is.
    let count = count_label(app);
    let sync = app.sync.enabled.then(|| app.sync.pill(app.now));
    let room = usize::from(area.right().saturating_sub(x + 1));
    let right = match &sync {
        Some(sync) if count.width() + 3 + sync.width() <= room => format!("{count} · {sync}"),
        Some(sync) => fit(sync, room),
        None => fit(&count, room),
    };
    let right_x = area.right().saturating_sub(right.width() as u16 + 1);
    let sync_at = sync.as_ref().map(|sync| {
        let width = sync.width().min(right.width()) as u16;
        (area.right().saturating_sub(width + 1), width)
    });
    if let Some(buffer) = buffer {
        for (x, text, style) in draws {
            if x < area.right() {
                buffer.set_stringn(x, area.y, &text, usize::from(area.right() - x), style);
            }
        }
        let style = if app.sync.shown() == raven_net::Status::Error { base.fg(theme.danger) } else { quiet };
        if right_x > x.saturating_sub(1) {
            buffer.set_string(right_x, area.y, &right, style);
        }
    }
    Header { labels, sync: sync_at }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    if area.width < 8 || area.height < 3 {
        return;
    }
    let list = rows_area(area);
    let count = app.list.rows.len();
    app.list.reveal(usize::from(list.height));
    let buffer = frame.buffer_mut();
    header(app, area, Some(buffer));
    let rule: String = "─".repeat(usize::from(area.width));
    buffer.set_string(area.x, area.y + 1, &rule, base.fg(theme.border));
    // Nothing to list: say why.
    if count == 0 {
        let (text, style) = empty_text(app);
        for (row, line) in text.iter().enumerate().take(usize::from(list.height.saturating_sub(1))) {
            let row_style = if row == 0 { style } else { quiet };
            buffer.set_stringn(
                list.x + 2,
                list.y + 1 + row as u16,
                line,
                usize::from(list.width - 3),
                row_style,
            );
        }
        return;
    }
    let now_ms = app.shell.clock.wall(app.now);
    let zone = app.shell.clock.zone;
    let tags_shown = area.width >= TAGS_FROM_WIDTH && app.list.mode != ListMode::Hnotes;
    for line in app.list.offset..(app.list.offset + usize::from(list.height)).min(app.list.line_count()) {
        let y = list.y + (line - app.list.offset) as u16;
        let index = match app.list.line(line) {
            Some(Line::Row(index)) => index,
            Some(Line::Group { label, count, folded, .. }) => {
                // A date group's header: open or folded, its name, how many notes are under it.
                // A folded one is a row the keyboard can be on.
                let selected = folded && app.list.line_of(app.list.selected) == line;
                let style = if selected { quiet.bg(theme.hover) } else { quiet };
                if selected {
                    buffer.set_style(Rect { y, height: 1, ..list }, style);
                    buffer.set_string(list.x, y, SELECTED_MARK, style.fg(theme.accent));
                }
                let icon = if folded { Icon::Folded } else { Icon::Unfolded };
                buffer.set_string(list.x + 1, y, icon.glyph(), style.fg(theme.muted));
                buffer.set_string(
                    list.x + 3,
                    y,
                    fit(&label, usize::from(list.width.saturating_sub(5))),
                    style.add_modifier(Modifier::BOLD),
                );
                let n = raven_core::date_groups::plural(count, "note");
                let x = list.x + 3 + label.width() as u16 + 2;
                if x + (n.width() as u16) < list.right() {
                    buffer.set_string(x, y, &n, style);
                }
                continue;
            }
            None => continue,
        };
        let Some(&at) = app.list.rows.get(index) else { continue };
        let selected = index == app.list.selected;
        let style = if selected { base.bg(theme.hover) } else { base };
        buffer.set_style(Rect { y, height: 1, ..list }, style);
        if selected {
            buffer.set_string(list.x, y, SELECTED_MARK, style.fg(theme.accent));
        }
        let (title, updated, extra, tags): (String, &str, String, Vec<String>) = match app.list.mode {
            ListMode::Hnotes => {
                let Some(h) = app.hnotes.listed().get(at) else { continue };
                let pages = match app.hnotes.pages.get(&h.id) {
                    Some(Ok(pages)) if pages.len() == 1 => "1 page".to_owned(),
                    Some(Ok(pages)) => format!("{} pages", pages.len()),
                    _ => String::new(),
                };
                (format!("{} {}", hnote_mark(), h.label()), h.updated_at.as_str(), pages, Vec::new())
            }
            _ => {
                let source = if app.list.mode == ListMode::Trash { &app.shell.trash } else { &app.notes };
                let Some(note) = source.get(at) else { continue };
                let tags = if tags_shown {
                    app.index.metadata(&note.id).map(|meta| meta.tags.clone()).unwrap_or_default()
                } else {
                    Vec::new()
                };
                // No share mark on a row: the lock / globe is the editor header's only (owner
                // 2026-11-16: "dont show the icons on the list of notes, it should only show in
                // the note editor page").
                (shown_title(&note.title), note.updated_at.as_str(), String::new(), tags)
            }
        };
        let time = when(updated, now_ms, &zone);
        let right = if extra.is_empty() { time } else { format!("{extra}   {time}") };
        let right_x = list.right().saturating_sub(right.width() as u16 + 1);
        buffer.set_string(right_x, y, &right, style.fg(theme.muted));
        let title_end = if tags_shown { list.x + TAGS_COLUMN - 2 } else { right_x.saturating_sub(2) };
        let room = usize::from(title_end.saturating_sub(list.x + 2));
        let title_style = if selected { style.add_modifier(Modifier::BOLD) } else { style };
        buffer.set_string(list.x + 2, y, fit(&title, room), title_style);
        if tags_shown && !tags.is_empty() {
            let text = tags.iter().map(|tag| format!("#{tag}")).collect::<Vec<_>>().join(" ");
            let room = usize::from(right_x.saturating_sub(list.x + TAGS_COLUMN + 2));
            buffer.set_string(list.x + TAGS_COLUMN, y, fit(&text, room), style.fg(theme.accent));
        }
    }
}

/// What an empty list says, first line first.
fn empty_text(app: &App) -> (Vec<String>, Style) {
    let theme = &app.theme;
    let base = Style::new().fg(theme.muted).bg(theme.bg);
    let filter = app.list.filter.trim();
    if !filter.is_empty() {
        return (vec![format!("no matches for “{filter}”"), "esc clears the search".to_owned()], base);
    }
    match app.list.mode {
        ListMode::Notes => match &app.shell.load_error {
            Some(error) if !app.loaded => (
                vec![format!("could not read the notes: {error}"), TRY_AGAIN.to_owned()],
                base.fg(theme.danger),
            ),
            _ if !app.loaded => (Vec::new(), base),
            _ => (vec![EMPTY.to_owned()], base),
        },
        ListMode::Trash => (vec![EMPTY_TRASH.to_owned(), "q goes back to the notes".to_owned()], base),
        ListMode::Hnotes => match &app.hnotes.error {
            Some(error) if !app.hnotes.loaded() => {
                let why = if error.token_rejected {
                    "api token rejected · check settings (:settings)".to_owned()
                } else {
                    format!("could not load handwritten notes: {}", error.message)
                };
                (vec![why, TRY_AGAIN.to_owned()], base.fg(theme.danger))
            }
            _ if !app.hnotes.loaded() => (vec![LOADING_HNOTES.to_owned()], base),
            _ => (vec![EMPTY_HNOTES.to_owned()], base),
        },
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let list = rows_area(area);
    let count = app.list.rows.len();
    match event.kind {
        MouseEventKind::ScrollDown => {
            let rows = usize::from(list.height);
            app.list.offset = (app.list.offset + WHEEL_ROWS).min(app.list.line_count().saturating_sub(rows));
            Vec::new()
        }
        MouseEventKind::ScrollUp => {
            app.list.offset = app.list.offset.saturating_sub(WHEEL_ROWS);
            Vec::new()
        }
        MouseEventKind::Down(MouseButton::Left) => {
            let at = Position::new(event.column, event.row);
            if event.row == area.y {
                let header = header(app, area, None);
                if let Some((_, _, mode)) =
                    header.labels.iter().find(|(x, width, _)| event.column >= *x && event.column < x + width)
                {
                    let mode = *mode;
                    if mode != app.list.mode {
                        set_mode(app, mode);
                        if mode == ListMode::Hnotes {
                            return crate::hnotes::ensure_list(app);
                        }
                    }
                    return Vec::new();
                }
                if header.sync.is_some_and(|(x, width)| event.column >= x && event.column < x + width) {
                    return app.run_command("sync.now");
                }
                return Vec::new();
            }
            if !list.contains(at) {
                return Vec::new();
            }
            // A press on a group's header folds or unfolds it.
            let line = app.list.offset + usize::from(event.row - list.y);
            if let Some(Line::Group { .. }) = app.list.line(line) {
                let row = (0..app.list.rows.len()).find(|&row| app.list.line_of(row) >= line);
                let Some(row) = row else { return Vec::new() };
                app.list.selected = row;
                return fold(app, Fold::Toggle);
            }
            let Some(Line::Row(row)) = app.list.line(line) else {
                return Vec::new();
            };
            if row >= count {
                return Vec::new();
            }
            let double = app
                .list
                .last_click
                .is_some_and(|(when, last)| last == row && app.now.saturating_sub(when) <= DOUBLE_CLICK_MS);
            let again = row == app.list.selected;
            app.list.last_click = Some((app.now, row));
            app.list.selected = row;
            if again || double {
                app.list.last_click = None;
                return activate(app);
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 3_600_000;

    /// The owner's list (2026-11-16, times from a read-only copy of ~/.raven, New York): in the
    /// held order securing (yesterday 21:53), orca (today 14:31), agent (today 12:52), raven
    /// (yesterday 19:22). A header per change between neighbours drew "yesterday / today /
    /// yesterday"; each group now comes once, newest first, the rows keeping their order in it.
    #[test]
    fn a_group_comes_once_whatever_order_the_rows_are_in() {
        let times = [
            "2026-11-16T02:53:21.781Z", // securing my digital life
            "2026-11-16T19:31:17.517Z", // orca harness
            "2026-11-16T17:52:39.724Z", // agent notes attributes
            "2026-11-16T00:22:35.691Z", // raven
            "2026-11-10T00:04:14.736Z", // lily pad walk ideas
        ];
        let now = raven_core::time::parse_iso("2026-11-16T19:55:00.000Z", &|_: i64| 0).expect("now");
        let zone: fn(i64) -> i64 = |_| -5 * HOUR;
        let (lines, line_of, rows) = group_lines(&[0, 1, 2, 3, 4], |at| times[at], now, &zone, None);
        let headers: Vec<String> = lines
            .iter()
            .filter_map(|line| match line {
                Line::Group { label, count, .. } => Some(format!("{label} {count}")),
                Line::Row(_) => None,
            })
            .collect();
        assert_eq!(headers, ["today 2", "yesterday 2", "last week 1"]);
        assert_eq!(rows, [1, 2, 0, 3, 4], "orca, agent; securing, raven; lily");
        assert_eq!(line_of, [1, 2, 4, 5, 7]);
    }

    #[test]
    fn times_read_like_the_plan_says() {
        // 2026-11-14 15:00 UTC is a Saturday.
        let now = parse_iso("2026-11-14T15:00:00Z", &|_| 0).expect("a time");
        let utc = |_: i64| 0;
        assert_eq!(when("2026-11-14T14:02:00Z", now, &utc), "14:02");
        assert_eq!(when("2026-11-13T23:59:00Z", now, &utc), "yesterday");
        assert_eq!(when("2026-11-09T10:00:00Z", now, &utc), "mon");
        assert_eq!(when("2026-11-02T10:00:00Z", now, &utc), "nov 2");
        assert_eq!(when("2025-10-03T10:00:00Z", now, &utc), "oct 3 2025");
        assert_eq!(when("not a time", now, &utc), "");
        // Local time decides the day: 23:30 UTC is tomorrow 01:30 two hours east.
        let east = |_: i64| 2 * HOUR;
        assert_eq!(when("2026-11-13T23:30:00Z", now, &east), "01:30");
    }

    #[test]
    fn a_held_list_keeps_its_rows_and_puts_new_ones_on_top() {
        let ids = |list: &[&str]| list.iter().map(|id| (*id).to_owned()).collect::<Vec<_>>();
        let held = ids(&["a", "b", "c"]);
        assert_eq!(held_order(ids(&["b", "a", "c"]), &held), ids(&["a", "b", "c"]));
        assert_eq!(held_order(ids(&["n", "b", "a"]), &held), ids(&["n", "a", "b"]));
    }
}
