//! Handwritten notes (H1, H2) — view-only, as on the desktop: the iPad (ravenh) is the single
//! writer, and this app reads the server's mirror through `/api/hnotes`.
//!
//! - [`list`]: the explorer's handwritten view (`HnoteList.svelte`): handwritten / bookmarks /
//!   search, the sort menu, date groups, a row's "bookmark", the error with "try again".
//! - [`pane`]: a handwritten note in the main pane (`HnotePane.svelte`, `PagePreview.svelte`):
//!   the title with "link…", the page previews in position order, the status row.
//!
//! The page previews are pictures on the API (`/api/hnotes/{id}/pages/{page}/blobs/preview?v=…`)
//! that need the api token, so the remote thread fetches them (`fetchApiImage`) into the blob
//! cache and the pane draws them with phase 8's picture path — the same decoding, protocols
//! (kitty, iTerm2, sixel) and half-block fallback as an embedded image, under the source name
//! `hnote:<cache path>`. There is no second image path.
//!
//! When things are asked for: the list when the handwritten view, a handwritten tab, the
//! spotlight or the link picker needs it and the last answer is older than 30 s
//! (`staleTime`); the open note and its pages when its tab is shown, then every 15 s while it
//! stays shown (`refetchInterval`), and again when the terminal gets the focus back
//! (`refetchOnFocus`). A note that is not shown is not polled.

pub mod list;
pub mod pane;

use std::collections::HashMap;
use std::sync::Arc;

use raven_core::workspace::{self, TabKind};
use raven_net::remote::{Hnote, HnotePage};
use raven_store::Settings;
use serde_json::Value;

use crate::app::App;
use crate::event::Command;
use crate::remote_worker::{RemoteError, RemoteEvent, RemoteRequest};
use crate::screens::explorer::Sort;
use crate::screens::{EXPLORER, HNOTE, HNOTE_SEARCH, NOTE, POPUP};
use crate::shell::{self, View, toast};

/// Where the list's order is kept (`twozero.hnotes.sort`), with the notes' values.
pub const SORT_KEY: &str = "twozero.hnotes.sort";
/// The source name phase 8's picture path knows a cached page preview by.
pub const PREVIEW_SOURCE: &str = "hnote:";
/// `staleTime` of the list.
pub const STALE_MS: u64 = 30_000;
/// `refetchInterval` of the open note and its pages.
pub const REFRESH_MS: u64 = 15_000;

/// The list's sections (`LibraryHeader.svelte` with `desktopSearch`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Section {
    #[default]
    Files,
    Bookmarks,
    Search,
}

impl Section {
    pub const ALL: [Section; 3] = [Section::Files, Section::Bookmarks, Section::Search];

    pub const fn label(self) -> &'static str {
        match self {
            Section::Files => "handwritten",
            Section::Bookmarks => "bookmarks",
            Section::Search => "search",
        }
    }
}

/// A row of the list.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    Group {
        key: String,
        label: String,
        count: usize,
        open: bool,
    },
    /// A handwritten note: its place in the listed answer.
    Hnote(usize),
}

/// What became of a page preview's fetch.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Preview {
    Loading,
    /// In the blob cache at this path.
    Ready(String),
    Failed(String),
}

/// The handwritten note in the main pane.
#[derive(Clone, Debug, Default)]
pub struct Pane {
    pub id: String,
    /// The first row shown (pages scroll as one column).
    pub scroll: u16,
    /// When the note and its pages are asked for again.
    pub next_refresh: Option<u64>,
    pub detail_loading: bool,
    pub pages_loading: bool,
    /// What the last frame drew that a press can land on.
    pub hits: Vec<(ratatui::layout::Rect, pane::Hit)>,
}

#[derive(Default)]
pub struct State {
    /// The last list the server sent.
    list: Option<Arc<Vec<Hnote>>>,
    /// Why the last request for the list failed (shown while there is no list).
    pub error: Option<RemoteError>,
    pub loading: bool,
    /// When the list last arrived (the app's clock).
    loaded_at: Option<u64>,
    pub section: Section,
    pub query: String,
    pub sort: Sort,
    pub collapsed: std::collections::HashSet<String>,
    pub rows: Vec<Row>,
    pub selected: usize,
    pub offset: usize,
    /// The selection moved: the next frame scrolls it into view.
    pub follow: bool,
    /// `useHnote` answers, by id.
    pub details: HashMap<String, Hnote>,
    /// `useHnotePages` answers, by id.
    pub pages: HashMap<String, Result<Vec<HnotePage>, RemoteError>>,
    /// Page preview fetches, by the stem they were asked under.
    pub previews: HashMap<String, Preview>,
    /// Retries of a page's preview, by page id (`attempt` in `PagePreview.svelte`).
    pub attempts: HashMap<String, u32>,
    pub pane: Option<Pane>,
    /// The active tab at the end of the last update, to see it change.
    last_active: Option<String>,
}

impl State {
    /// The handwritten notes as the server last listed them.
    pub fn listed(&self) -> &[Hnote] {
        self.list.as_deref().map_or(&[], Vec::as_slice)
    }

    pub fn loaded(&self) -> bool {
        self.list.is_some()
    }

    /// A handwritten note by id: the open note's own answer first, then the list's row.
    pub fn find(&self, id: &str) -> Option<&Hnote> {
        self.details.get(id).or_else(|| self.listed().iter().find(|h| h.id == id))
    }

    /// The handwritten note on a row of the list.
    pub fn at(&self, row: usize) -> Option<&Hnote> {
        match self.rows.get(row)? {
            Row::Hnote(at) => self.listed().get(*at),
            Row::Group { .. } => None,
        }
    }
}

/// A handwritten note's label everywhere (`title ?? 'untitled'`).
pub fn title(app: &App, id: &str) -> String {
    app.hnotes.find(id).map_or("untitled", Hnote::label).to_owned()
}

/// Takes what `settings.json` holds for the list.
pub fn restore(app: &mut App, settings: &Settings) {
    app.hnotes.sort = Sort::from_setting(settings.get_str(SORT_KEY));
}

/// The id of the handwritten note the active tab shows.
pub fn shown_id(app: &App) -> Option<String> {
    let active = app.shell.workspace.active.as_deref().filter(|id| !id.is_empty())?;
    (workspace::tab_kind(active) == TabKind::Hnote).then(|| workspace::tab_entity_id(active).to_owned())
}

/// Asks for the list when there is none yet or it is stale, and none is on its way.
pub fn ensure_list(app: &mut App) -> Vec<Command> {
    let state = &app.hnotes;
    let fresh = state.loaded_at.is_some_and(|at| app.now.saturating_sub(at) < STALE_MS);
    if state.loading || fresh {
        return Vec::new();
    }
    refetch_list(app)
}

/// Asks for the list now ("try again", a bookmark changed).
pub fn refetch_list(app: &mut App) -> Vec<Command> {
    app.hnotes.loading = true;
    vec![Command::Remote(RemoteRequest::Hnotes)]
}

/// Opens a handwritten note as a tab (the list's row, the spotlight), with the keyboard in it.
pub fn open(app: &mut App, id: &str) -> Vec<Command> {
    let tab = workspace::hnote_tab(id);
    let next = workspace::open_note(&app.shell.workspace, &tab);
    let mut commands = shell::set_workspace(app, next, false);
    app.shell.view = View::Hnotes;
    commands.extend(after_tab_change(app));
    if app.focus != POPUP {
        app.set_focus(HNOTE);
    }
    commands
}

/// "bookmark" / "remove bookmark" on a row: library metadata the server lets this app edit.
pub fn bookmark(id: &str, on: bool) -> Vec<Command> {
    vec![Command::Remote(RemoteRequest::BookmarkHnote { id: id.to_owned(), on })]
}

fn fnv1a(text: &str) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

/// The address a page's preview is fetched from: as the server gave it, with `retry=N` after
/// a failure so a retry is a fresh request (`requestUrl` in `PagePreview.svelte`).
pub fn request_url(url: &str, attempt: u32) -> String {
    if attempt > 0 && (url.starts_with("http://") || url.starts_with("https://")) {
        let joiner = if url.contains('?') { '&' } else { '?' };
        format!("{url}{joiner}retry={attempt}")
    } else {
        url.to_owned()
    }
}

/// The cache stem of a page's preview: a new address (`?v=` moved) or a retry is a new stem,
/// so nothing stale is drawn from a cache.
pub fn preview_stem(hnote: &str, page: &HnotePage, attempt: u32) -> Option<String> {
    let url = page.shown_url()?;
    let safe = |id: &str| id.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect::<String>();
    Some(format!("hnotes/{}/{}-{:016x}-{attempt}", safe(hnote), safe(&page.id), fnv1a(url)))
}

/// Asks for the previews of the pages of `hnote` that have none yet.
fn want_previews(app: &mut App, hnote: &str) -> Vec<Command> {
    let Some(Ok(pages)) = app.hnotes.pages.get(hnote) else { return Vec::new() };
    let mut commands = Vec::new();
    for page in pages.clone() {
        let attempt = app.hnotes.attempts.get(&page.id).copied().unwrap_or(0);
        let (Some(stem), Some(url)) = (preview_stem(hnote, &page, attempt), page.shown_url()) else {
            continue;
        };
        if app.hnotes.previews.contains_key(&stem) {
            continue;
        }
        app.hnotes.previews.insert(stem.clone(), Preview::Loading);
        commands.push(Command::Remote(RemoteRequest::Preview { key: stem, url: request_url(url, attempt) }));
    }
    commands
}

/// "retry page N": the preview is asked for again under a new stem.
pub fn retry(app: &mut App, hnote: &str, page: &str) -> Vec<Command> {
    *app.hnotes.attempts.entry(page.to_owned()).or_insert(0) += 1;
    want_previews(app, hnote)
}

/// Asks for the shown note and its pages.
fn refresh_pane(app: &mut App) -> Vec<Command> {
    let now = app.now;
    let Some(pane) = &mut app.hnotes.pane else { return Vec::new() };
    pane.next_refresh = Some(now + REFRESH_MS);
    let mut commands = Vec::new();
    if !pane.detail_loading {
        pane.detail_loading = true;
        commands.push(Command::Remote(RemoteRequest::Hnote { id: pane.id.clone() }));
    }
    if !pane.pages_loading {
        pane.pages_loading = true;
        commands.push(Command::Remote(RemoteRequest::Pages { id: pane.id.clone() }));
    }
    commands
}

/// The active tab changed: the rail follows it (`NoteScreen.svelte`'s effect), and a newly
/// shown note is asked for.
fn after_tab_change(app: &mut App) -> Vec<Command> {
    let active = app.shell.workspace.active.clone().filter(|id| !id.is_empty());
    if active == app.hnotes.last_active {
        return Vec::new();
    }
    app.hnotes.last_active.clone_from(&active);
    match active.as_deref().map(workspace::tab_kind) {
        Some(TabKind::Hnote) => app.shell.view = View::Hnotes,
        Some(TabKind::Note) if app.shell.view == View::Hnotes => app.shell.view = View::Notes,
        _ => {}
    }
    let shown = shown_id(app);
    if app.hnotes.pane.as_ref().map(|pane| &pane.id) == shown.as_ref() {
        return Vec::new();
    }
    app.hnotes.pane = shown.map(|id| Pane { id, ..Pane::default() });
    refresh_pane(app)
}

/// The end of every update: tab changes, the list when something shows it, the 15 s refresh of
/// the shown note, and the keyboard leaving a pane that is gone.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    if app.quitting {
        return;
    }
    let mut extra = after_tab_change(app);
    let wants_list = app.shell.view == View::Hnotes
        || app.shell.workspace.tabs.iter().any(|tab| workspace::tab_kind(tab) == TabKind::Hnote);
    if wants_list && app.hnotes.error.is_none() {
        extra.extend(ensure_list(app));
    }
    if app.hnotes.pane.as_ref().and_then(|pane| pane.next_refresh).is_some_and(|at| at <= app.now) {
        extra.extend(refresh_pane(app));
    }
    // The keyboard does not stay in a pane or a field that is not drawn.
    let pane_gone = app.focus == HNOTE && !pane::is_drawn(app);
    let field_gone = app.focus == HNOTE_SEARCH
        && (app.shell.view != View::Hnotes
            || app.hnotes.section != Section::Search
            || app.layout().explorer.is_none());
    if pane_gone || field_gone {
        app.focus = if app.layout().explorer.is_some() { EXPLORER } else { NOTE };
    }
    if !extra.is_empty() {
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.splice(at..at, extra);
    }
}

/// When the shown note is asked for again.
pub fn next_deadline(app: &App) -> Option<u64> {
    app.hnotes.pane.as_ref().and_then(|pane| pane.next_refresh)
}

/// The terminal got the focus back: the shown note, its pages and a stale list are asked for
/// again (`refetchOnFocus`).
pub fn focus_gained(app: &mut App) -> Vec<Command> {
    let mut commands = refresh_pane(app);
    if app.hnotes.loaded() {
        commands.extend(ensure_list(app));
    }
    commands
}

/// An answer about handwritten notes. `None` when it is not one.
pub fn on_event(app: &mut App, event: &RemoteEvent) -> Option<Vec<Command>> {
    match event {
        RemoteEvent::Hnotes(answer) => {
            app.hnotes.loading = false;
            match answer {
                Ok(list) => {
                    app.hnotes.list = Some(Arc::new(list.clone()));
                    app.hnotes.error = None;
                    app.hnotes.loaded_at = Some(app.now);
                }
                // A list already on screen stays; the error shows while there is none.
                Err(error) => app.hnotes.error = Some(error.clone()),
            }
            list::rebuild(app, None);
            crate::graph::hnotes_changed(app);
            shell::palette::hnotes_changed(app);
            Some(Vec::new())
        }
        RemoteEvent::Hnote { id, answer } => {
            if let Some(pane) = app.hnotes.pane.as_mut().filter(|pane| pane.id == *id) {
                pane.detail_loading = false;
            }
            if let Ok(hnote) = answer {
                app.hnotes.details.insert(id.clone(), hnote.clone());
            }
            Some(Vec::new())
        }
        RemoteEvent::Pages { id, answer } => {
            if let Some(pane) = app.hnotes.pane.as_mut().filter(|pane| pane.id == *id) {
                pane.pages_loading = false;
            }
            // A refresh that failed leaves the pages already shown.
            let keep = answer.is_err() && matches!(app.hnotes.pages.get(id), Some(Ok(_)));
            if !keep {
                app.hnotes.pages.insert(id.clone(), answer.clone());
            }
            Some(want_previews(app, id))
        }
        RemoteEvent::Preview { key, answer } => {
            let state = match answer {
                Ok(rel) => Preview::Ready(rel.clone()),
                Err(error) => Preview::Failed(error.message.clone()),
            };
            app.hnotes.previews.insert(key.clone(), state);
            Some(Vec::new())
        }
        RemoteEvent::Bookmarked { answer, .. } => {
            if let Err(error) = answer {
                toast::error(app, &error.message);
            }
            Some(refetch_list(app))
        }
        _ => None,
    }
}

/// F6 while a handwritten note is in the main pane: the explorer and the pane, and round again.
pub fn focus_next(app: &mut App) -> Option<Vec<Command>> {
    if !pane::is_drawn(app) || app.full_screen.is_some() {
        return None;
    }
    if app.focus == HNOTE && app.layout().explorer.is_some() {
        app.set_focus(EXPLORER);
    } else {
        app.set_focus(HNOTE);
    }
    Some(Vec::new())
}

/// The list's order, kept like the notes' (`twozero.hnotes.sort`).
pub fn set_sort(app: &mut App, sort: Sort) -> Vec<Command> {
    if app.hnotes.sort == sort {
        return Vec::new();
    }
    app.hnotes.sort = sort;
    list::rebuild(app, None);
    vec![Command::SaveSetting { key: SORT_KEY, value: Value::from(sort.setting()) }]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn page(url: Option<&str>) -> HnotePage {
        HnotePage {
            id: "p1".into(),
            hnote_id: "h".into(),
            position: 0,
            preview_url: url.map(str::to_owned),
            drawing_url: None,
            background_url: None,
            template: "blank".into(),
            created_at: String::new(),
            updated_at: String::new(),
        }
    }

    #[test]
    fn a_retry_is_a_fresh_request_and_a_new_cache_stem() {
        assert_eq!(request_url("http://h/p?v=1", 0), "http://h/p?v=1");
        assert_eq!(request_url("http://h/p?v=1", 2), "http://h/p?v=1&retry=2");
        assert_eq!(request_url("http://h/p", 1), "http://h/p?retry=1");
        assert_eq!(request_url("data:image/png;base64,AA", 1), "data:image/png;base64,AA");
        let first = preview_stem("h", &page(Some("http://h/p?v=1")), 0).expect("a stem");
        assert_ne!(Some(first.clone()), preview_stem("h", &page(Some("http://h/p?v=1")), 1));
        assert_ne!(Some(first.clone()), preview_stem("h", &page(Some("http://h/p?v=2")), 0));
        assert!(first.starts_with("hnotes/h/p1-"));
        assert_eq!(preview_stem("h", &page(None), 0), None);
        assert_eq!(preview_stem("../x", &page(Some("u")), 0).map(|s| s.starts_with("hnotes/x/")), Some(true));
    }
}
